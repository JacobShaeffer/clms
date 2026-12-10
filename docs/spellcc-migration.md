# SpellCC to SPELL Hub migration

Rehearsal draft, December 9, 2026

Use this runbook to capture a SpellCC PostgreSQL snapshot, stage its content files on the SPELL Hub production server, and verify the staged files. The rehearsal will make the imported records visible in the live SPELL Hub app. Complete the production import and reset procedures after validating them in the first rehearsal.

## Hosts and data scope

| Location | Details |
| --- | --- |
| SpellCC source | `solarspell@10.177.128.16`, PostgreSQL database `sscc_production`, Active Storage directory `/srv/sscc/storage` |
| SPELL Hub production | `solarspell@10.173.14.201` (`solarspellwebserver`), PostgreSQL database `spellhub_production`, Docker volume `spellhub_storage` |
| Operator laptop | Can SSH to both hosts and relay the transfer |
| Development workspace | `/workspaces/spellhub`, with an ignored `tmp/` directory for dumps and manifests |

Import content records, their files, metadata types and values, and all SpellCC user accounts. Map legacy user IDs to SPELL Hub user IDs to preserve attribution. Use an existing SPELL Hub account and its credentials for any confirmed email match. Keep newly imported accounts inactive during the rehearsal. Copy compatible bcrypt hashes for new accounts, with password resets as the fallback. The account import excludes reset tokens, session state, and sign-in history. SpellCC uses bcrypt without a password pepper.

The December 9 snapshot contains 7,481 content records and 176 users. Its content files total **168,975,837,254 bytes** (157.4 GiB). Skip copyright permission records and their attachments. SpellCC has no libraries.

## Export the latest SpellCC database

On the **SpellCC PostgreSQL host**, confirm `sscc_production` is the live database and run the export. The private directory and file are owned by the operator. The `pg_restore` check reads the archive and writes its SQL to `/dev/null`. [PostgreSQL pg_dump](https://www.postgresql.org/docs/14/app-pgdump.html) · [PostgreSQL pg_restore](https://www.postgresql.org/docs/14/app-pgrestore.html)

```bash
(
  umask 077
  dump_dir=$(mktemp -d "$HOME/spellcc-export.XXXXXX") &&
  dump="$dump_dir/spellcc-$(date -u +%F).dump" &&
  sudo -u postgres pg_dump --format=custom --dbname=sscc_production > "$dump" &&
  pg_restore --file=/dev/null "$dump" &&
  sha256sum "$dump"
)
```

Copy the archive over SSH into the development workspace's `tmp/` directory. If you need to relay the archive, download it with your laptop's SSH or SFTP client and upload it into the workspace. Compare `sha256sum` after copying. Keep dumps in private locations because they contain account data and password hashes. Use the path printed by the export when transferring the file.

For the official move, pause SpellCC writes while taking a fresh dump and a matching storage snapshot. If copying from the live storage directory, keep writes paused through the final transfer and checksum verification. Regenerate the manifest from the final dump.

## Generate the content upload manifest

From the **development workspace** repository root, set `dump` and `manifest` for the snapshot. The script reads the PostgreSQL archive without connecting to a database. It selects one Active Storage file per existing content record and writes its relative path, byte size, and checksum.

```bash
dump=tmp/spellcc-2026-12-09.dump
manifest=tmp/spellcc-content-uploads-2026-12-09.tsv

ruby - "$dump" "$manifest" <<'RUBY'
require "base64"
require "open3"
require "set"
require "tempfile"

dump, manifest = ARGV
tables = %w[contents active_storage_attachments active_storage_blobs]
table_options = tables.map { |name| "--table=#{name}" }
rows = {}
table = nil
columns = nil

command = ["pg_restore", "--data-only", "--file=-", *table_options, dump]
Open3.popen2(*command) do |stdin, stdout, process|
  stdin.close
  stdout.each_line(chomp: true) do |line|
    if table
      if line == '\.'
        table = nil
      else
        fields = line.split("\t", -1)
        abort "Unexpected field count in #{table}" unless fields.size == columns.size
        rows.fetch(table) << columns.zip(fields).to_h
      end
    elsif (header = line.match(/\ACOPY public\.(\w+) \(([^)]+)\) FROM stdin;\z/))
      table = header[1]
      columns = header[2].split(", ")
      rows[table] = []
    end
  end
  abort "Could not read the SpellCC archive" unless process.value.success?
end

content_ids = rows.fetch("contents").map { |row| row.fetch("id") }.to_set
files = rows.fetch("active_storage_attachments").select do |row|
  row.values_at("record_type", "name") == %w[Content file] && content_ids.include?(row.fetch("record_id"))
end
unless content_ids.any? && files.size == content_ids.size && files.map { |row| row.fetch("record_id") }.uniq.size == content_ids.size
  abort "Expected one file attached to each content record"
end

blobs = rows.fetch("active_storage_blobs").to_h { |row| [row.fetch("id"), row] }
entries = files.map do |file|
  blob = blobs.fetch(file.fetch("blob_id"))
  key = blob.fetch("key")
  abort "Unexpected storage key or service" unless /\A[A-Za-z0-9]{4,}\z/.match?(key) && blob.fetch("service_name") == "local"
  size = Integer(blob.fetch("byte_size"), 10)
  checksum = blob.fetch("checksum")
  abort "Invalid blob size or checksum" unless size >= 0 && Base64.strict_decode64(checksum).bytesize == 16

  [File.join(key[0, 2], key[2, 2], key), size, checksum]
end.sort_by(&:first)
abort "Duplicate storage paths" unless entries.map(&:first).uniq.size == entries.size

Tempfile.create(["spellcc-content-uploads-", ".tsv"], File.dirname(manifest)) do |file|
  entries.each { |entry| file.puts entry.join("\t") }
  file.flush
  File.rename(file.path, manifest)
end
puts "#{entries.size} files, #{entries.sum { |_, size, _| size }} bytes written to #{manifest}"
RUBY
```

Copy the manifest to `solarspell`'s home directory on the **SPELL Hub production server**. From the laptop, run the following once the file is available in the current directory. Keep a copy of the manifest with its dump.

```bash
scp spellcc-content-uploads-2026-12-09.tsv solarspell@10.173.14.201:~/
```

The first rehearsal transfer uses a list of 7,663 files and 169,021,043,230 bytes that includes copyright attachments. Let that transfer finish and use the content manifest for verification and import.

## Open the laptop SSH relay

The servers' direct TCP connections on port 22 timed out during the rehearsal. From the **laptop**, open the relay using the working numeric addresses. Keep the laptop awake, connected, and on power for the transfer. Screen locking is fine. [OpenSSH remote forwarding](https://man.openbsd.org/ssh.1#R)

```bash
ssh -NT -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
  -R 127.0.0.1:22222:10.177.128.16:22 \
  solarspell@10.173.14.201
```

On **SPELL Hub**, check that the local address is `127.0.0.1:22222`. The hostname test should print `spellcc`. If prompted for trust, compare the fingerprint with `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` run on SpellCC through a trusted session. [OpenSSH host key verification](https://man.openbsd.org/ssh.1#VERIFYING_HOST_KEYS)

```bash
ss -ltn '( sport = :22222 )'
ssh -p 22222 -o HostKeyAlias=spellcc solarspell@127.0.0.1 hostname
```

An empty listener check means the tunnel is absent. Check the laptop terminal and rerun the tunnel command with `-v` for SSH diagnostics. If remote forwarding is unavailable, use the same manifest paths for two rsync transfers, first into private staging on the laptop and then into staging on SPELL Hub. The laptop needs free space for the full upload set in that case.

## Stage and verify the content files

On **SPELL Hub**, use a private staging directory. Verify available space with `df -hT "$HOME"`. Set `manifest` to the file copied for the current snapshot. Keep the commands in the same shell so `stage` and `manifest` stay set.

```bash
stage="$HOME/spellcc-import"
manifest="$HOME/spellcc-content-uploads-2026-12-09.tsv"

install -d -m 700 "$stage" "$stage/uploads" &&
  cut -f1 "$manifest" > "$stage/content-upload-paths.txt" &&
  rsync -rtv --dry-run --stats \
    -e 'ssh -p 22222 -o HostKeyAlias=spellcc' \
    --files-from="$stage/content-upload-paths.txt" \
    solarspell@127.0.0.1:/srv/sscc/storage/ "$stage/uploads/"
```

Compare the dry-run regular file count and total size with the manifest summary. For the December 9 content list, expect 7,481 regular files and 168,975,837,254 bytes. Once those match, start the transfer. If the connection drops, reopen the laptop relay and rerun the transfer with the same staging directory and file list.

```bash
rsync -rt --stats --info=progress2 --partial-dir=.rsync-partial \
  -e 'ssh -p 22222 -o HostKeyAlias=spellcc' \
  --files-from="$stage/content-upload-paths.txt" \
  solarspell@127.0.0.1:/srv/sscc/storage/ "$stage/uploads/"
```

After rsync completes, verify each staged content file against its expected size and Active Storage checksum. Run this on SPELL Hub in the same shell with Ruby available. The check succeeds when it verifies the full content count.

```bash
ruby -r digest/md5 - "$stage/uploads" "$manifest" <<'RUBY'
root, manifest = ARGV
verified = 0
failures = 0

File.foreach(manifest, chomp: true) do |line|
  relative_path, size, checksum = line.split("\t", -1)
  abort "Invalid manifest path" unless %r{\A([A-Za-z0-9]{2})/([A-Za-z0-9]{2})/\1\2[A-Za-z0-9]*\z}.match?(relative_path)

  path = File.join(root, relative_path)
  matches = File.file?(path) && File.size(path) == Integer(size, 10) && Digest::MD5.file(path).base64digest == checksum
  if matches
    verified += 1
  else
    failures += 1
    warn "Missing file or size/checksum mismatch: #{relative_path}" if failures <= 20
  end
end

puts "Verified #{verified} files with #{failures} failures"
abort "Upload verification failed" if failures.positive? || verified.zero?
RUBY
```

Close the laptop tunnel after the transfer. Retain the staging directory, dump, manifest, and verification summary for the rehearsal.

## Production import and rehearsal reset

The first rehearsal still needs to validate the database import, installation into `spellhub_storage`, and reset. Record the exact commands and results here as each step is completed.

1. Validate the mapping in a scratch database. Check content, user attribution, and metadata links against the source counts. Resolve text notes and duplicate titles or files before the live import. Record the 26 dangling metadata links from the December 9 dump in the import summary.
2. Before applying the live rehearsal, pause writes and jobs and take a private baseline backup of `spellhub_production` and `spellhub_storage`. Verify both backups and record the baseline counts and backup paths for the reset.
3. Apply the validated import to the live app. Install the files from the content manifest into the persistent volume at their expected relative paths and verify the app can read them. Check the usual production URL for content, working downloads, metadata, and individual curator attribution.
4. Restore the verified baseline before the official move. Confirm the baseline accounts, counts, and storage after the reset. Repeat the process with a fresh SpellCC dump and matching files at cutover.
