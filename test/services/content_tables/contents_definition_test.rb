require "test_helper"

class ContentTables::ContentsDefinitionTest < ActiveSupport::TestCase
  StateDouble = Data.define(:q, :filters, :selected_column_keys, :sort_column, :sort_direction)

  setup do
    @first = contents(:one)
    @second = contents(:two)
    @first.update_columns(
      title: "River Archive",
      display_title: "First Display",
      description: "Hydrology notes",
      year_of_publication: 2025,
      additional_notes: "Includes watershed maps",
      created_at: Time.zone.local(2026, 1, 2),
      updated_at: Time.zone.local(2026, 1, 3)
    )
    @second.update_columns(
      title: "Mountain File",
      display_title: "River Display",
      description: "Geology notes",
      year_of_publication: 2026,
      additional_notes: "Companion field guide",
      created_at: Time.zone.local(2026, 1, 1),
      updated_at: Time.zone.local(2026, 1, 4)
    )
    users(:one).update_column(:name, "Zulu Author")
    users(:two).update_column(:name, "Alpha Author")
    metadata_types(:one).update_column(:name, "Subject")
    metadata_types(:two).update_column(:name, "Language")
    Metadatum.find_by!(metadata_type: metadata_types(:one)).update_column(:name, "History")
    Metadatum.find_by!(metadata_type: metadata_types(:two)).update_column(:name, "English")
    @metadata_types = MetadataType.order(:order, :name, :id).to_a
    @definition = build_definition
  end

  test "defines current content and dynamic metadata columns and defaults" do
    assert_equal ContentTables::ContentsDefinition::STATE_KEY, @definition.state_key
    assert_equal "contents_table", @definition.frame_id
    assert_equal "Search by Title", @definition.search_placeholder
    assert @definition.selectable?
    assert_nil @definition.selection_form_id
    assert_equal %w[issues id title display_title description year_of_publication additional_notes created_at updated_at added_by],
      @definition.columns_for_group(:content).map(&:key)
    assert_equal @metadata_types.map { |type| "metadata_type:#{type.id}" },
      @definition.columns_for_group(:metadata).map(&:key)
    assert_equal %w[issues title created_at added_by] + @metadata_types.first(2).map { |type| "metadata_type:#{type.id}" },
      @definition.default_column_keys
    assert_equal "content_tables/issues_cell", @definition.column("issues").cell_partial
    assert @definition.column("issues").filterable?
    refute @definition.column("issues").sortable?
    assert_equal [ :content, :metadata, :library, :advanced ], @definition.filter_groups.map { |group| group.fetch(:key) }
    assert_equal [ "libraries" ], @definition.columns_for_group(:library).map(&:key)
    refute_includes @definition.default_column_keys, "libraries"
    assert_equal %w[issues id title display_title year_of_publication added_by],
      @definition.columns_for_filter_group(:content).map(&:key)
    assert_equal %w[created_at updated_at description additional_notes],
      @definition.columns_for_filter_group(:advanced).map(&:key)
    assert_equal "No metadata types available.",
      @definition.groups.find { |group| group[:key] == :metadata }[:empty_message]
  end

  test "quick search remains title only and is case insensitive" do
    assert_equal [ @first.id ], relation_for(q: "River").ids
    assert_equal [ @first.id ], relation_for(q: "river").ids
  end

  test "libraries filter and sort by current authorized library names without duplicate content" do
    alpha = Library.create!(name: "alpha Library", user: users(:one))
    zulu = Library.create!(name: "Zulu Library", user: users(:one))
    alpha_folder = alpha.current_version.library_folders.create!(name: "Guides", user: users(:one))
    zulu_folder = zulu.current_version.library_folders.create!(name: "Guides", user: users(:one))
    LibraryFolderContent.create!(library_folder: alpha_folder, content: @first)
    [ @first, @second ].each { |content| LibraryFolderContent.create!(library_folder: zulu_folder, content:) }
    unplaced = @first.dup
    unplaced.save!(validate: false)
    @definition = build_definition(library_scope: Library.all)

    assert_equal [ @first.id ], relation_for(filters: { "libraries" => { "value" => "ALPHA" } }).ids
    assert_equal [ @first.id, @second.id ].sort,
      relation_for(filters: { "libraries" => { "value" => "library" } }).ids.sort
    assert_equal [ @first.id, @second.id, unplaced.id ], relation_for(
      selected_column_keys: [ "libraries" ], sort_column: "libraries", sort_direction: "asc"
    ).ids
    assert_equal [ @second.id, @first.id, unplaced.id ], relation_for(
      selected_column_keys: [ "libraries" ], sort_column: "libraries", sort_direction: "desc"
    ).ids

    @definition = build_definition(library_scope: Library.where(id: alpha.id))
    assert_empty relation_for(filters: { "libraries" => { "value" => "Zulu" } }).ids
  end

  test "memberships are prepared only for displayed records when libraries is selected" do
    library = Library.create!(name: "Paged Library", user: users(:one))
    folder = library.current_version.library_folders.create!(name: "Guides", user: users(:one))
    [ @first, @second ].each { |content| LibraryFolderContent.create!(library_folder: folder, content:) }
    definition = build_definition(library_scope: Library.all)
    state = StateDouble.new(q: "", filters: {}, selected_column_keys: [ "title" ], sort_column: nil, sort_direction: nil)

    assert_no_queries { definition.prepare_records(records: [ @first ], state:) }
    assert_empty definition.libraries_for(@first)

    state = state.with(selected_column_keys: [ "libraries" ])
    assert_queries_count(1) { definition.prepare_records(records: [ @first ], state:) }
    assert_equal [ library.id ], definition.libraries_for(@first).map(&:id)
    assert_empty definition.libraries_for(@second)

    assert_queries_count(1) { definition.prepare_records(records: [ @first, @second ], state:) }
    assert_no_queries { [ @first, @second ].each { |content| definition.libraries_for(content) } }
  end

  test "built-in content filters apply text number date range and added-by values" do
    assert_equal [ @first.id ], relation_for(filters: { "description" => { "value" => "hydrology" } }).ids
    assert_equal [ @first.id ], relation_for(filters: { "additional_notes" => { "value" => "WATERSHED" } }).ids
    assert_equal [ @first.id ], relation_for(filters: { "year_of_publication" => { "value" => 2025 } }).ids
    assert_equal [ @first.id ], relation_for(filters: {
      "created_at" => { "from" => "2026-01-02", "to" => "2026-01-02" }
    }).ids
    assert_equal [ @second.id ], relation_for(filters: { "added_by" => { "value" => "alpha" } }).ids
  end

  test "metadata columns filter sort and render values" do
    subject_type = metadata_types(:one)
    history = Metadatum.find_by!(metadata_type: subject_type, name: "History")
    alpha = Metadatum.create!(
      name: "Alpha",
      metadata_type: subject_type,
      user: users(:one),
      under_review: false
    )
    @second.metadata << alpha
    subject_key = "metadata_type:#{subject_type.id}"

    assert_instance_of ContentTables::Filters::Metadata, @definition.column(subject_key).filter
    assert_equal [ @first.id ], relation_for(
      filters: { subject_key => { "metadatum_ids" => [ history.id ] } }
    ).ids
    assert_equal [ @second.id, @first.id ], relation_for(
      selected_column_keys: [ subject_key ],
      sort_column: subject_key,
      sort_direction: "asc"
    ).ids
    assert_equal "History", @definition.column(subject_key).value(@first.reload)
  end

  test "metadata filters use OR within a type and AND between types" do
    subject_type = metadata_types(:one)
    language_type = metadata_types(:two)
    history = Metadatum.find_by!(metadata_type: subject_type, name: "History")
    french = Metadatum.create!(
      name: "French",
      metadata_type: language_type,
      user: users(:one),
      under_review: false
    )
    science = Metadatum.create!(
      name: "Science",
      metadata_type: subject_type,
      user: users(:one),
      under_review: true
    )
    @second.metadata << science
    @first.metadata << french

    subject_key = "metadata_type:#{subject_type.id}"
    language_key = "metadata_type:#{language_type.id}"

    assert_equal [ @second.id, @first.id ].sort, relation_for(
      filters: { subject_key => { "metadatum_ids" => [ history.id, science.id ] } }
    ).ids.sort
    assert_equal [ @first.id ], relation_for(
      filters: {
        subject_key => { "metadatum_ids" => [ history.id, science.id ] },
        language_key => { "metadatum_ids" => [ french.id ] }
      }
    ).ids
  end

  test "fixed sorting retains case-insensitive null-last current behavior" do
    @first.update_column(:description, nil)

    assert_equal [ @second.id, @first.id ], relation_for(
      selected_column_keys: [ "description" ],
      sort_column: "description",
      sort_direction: "asc"
    ).ids
    assert_equal [ @second.id, @first.id ], relation_for(
      selected_column_keys: [ "description" ],
      sort_column: "description",
      sort_direction: "desc"
    ).ids
  end

  test "callers can replace and remove columns and replace complete rows" do
    replacement = ContentTables::Column.new(
      key: "title",
      label: "Custom title",
      group: :content,
      cell: ->(content) { content.title.upcase }
    )
    definition = build_definition(
      additional_columns: [ replacement ],
      excluded_column_keys: [ "description" ],
      row_partial: "custom/content_row"
    )

    assert_equal 1, definition.columns.count { |column| column.key == "title" }
    assert_nil definition.column("description")
    assert_equal "RIVER ARCHIVE", definition.column("title").value(@first)
    assert_equal "custom/content_row", definition.row_partial
  end

  test "derives its DOM prefix from a custom frame id" do
    definition = build_definition(frame_id: "shelf_42_contents_table")

    assert_equal "shelf-42-contents", definition.dom_prefix
    assert_equal "shelf-42-contents-advanced-filters", definition.dom_id("advanced-filters")
  end

  test "accepts a form id for selected content rows" do
    definition = build_definition(selection_form_id: "bulk-action-form")

    assert_equal "bulk-action-form", definition.selection_form_id
  end

  test "issue flags preload attachment presence without loading file blobs" do
    @first.file.attach(io: StringIO.new("preload test"), filename: "preload.pdf", content_type: "application/pdf")
    records = relation_for.to_a

    records.each do |record|
      assert record.association(:file_attachment).loaded?
      refute record.file_attachment.association(:blob).loaded? if record.file_attachment
      assert_no_queries { @definition.issues_for(record).severity }
    end

    records = relation_for(selected_column_keys: [ "title" ]).to_a
    records.each { |record| refute record.association(:file_attachment).loaded? }
  end

  private

  def build_definition(**options)
    ContentTables::ContentsDefinition.new(
      source: Content.includes(:user, metadata: :metadata_type),
      metadata_types: @metadata_types,
      update_path: "/contents/table",
      reset_path: "/contents/reset_table",
      **options
    )
  end

  def relation_for(
    q: "",
    filters: {},
    selected_column_keys: @definition.default_column_keys,
    sort_column: nil,
    sort_direction: nil
  )
    state = StateDouble.new(q:, filters:, selected_column_keys:, sort_column:, sort_direction:)
    @definition.relation_for(state)
  end
end
