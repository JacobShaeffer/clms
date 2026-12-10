require "test_helper"
require "stringio"
require "uri"

class ContentsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  CONTENTS_TABLE_KEY = "contents.index"
  TURBO_FRAME_HEADERS = { "Turbo-Frame" => "modal" }.freeze
  TURBO_STREAM_HEADERS = TURBO_FRAME_HEADERS.merge("Accept" => "text/vnd.turbo-stream.html").freeze

  self.fixture_table_names = []

  setup do
    Content.destroy_all

    @user = User.create!(
      name: "Filter User",
      email: "filter-user@example.com",
      password: "password",
      role: :volunteer
    )
    sign_in @user

    @metadata_type = MetadataType.create!(
      name: "Subject",
      order: 1,
      user: @user
    )
    @history = Metadatum.create!(
      name: "History",
      metadata_type: @metadata_type,
      user: @user,
      under_review: false
    )
    @science = Metadatum.create!(
      name: "Science",
      metadata_type: @metadata_type,
      user: @user,
      under_review: false
    )

    @matching_content = create_content!(
      title: "River Archive",
      display_title: "Display Match",
      description: "Hydrology field notes"
    )
    @other_content = create_content!(
      title: "Mountain File",
      display_title: "Display Miss",
      description: "Geology field notes"
    )
    @matching_content.metadata << @history
    @other_content.metadata << @science
  end

  test "index renders row selection and the active shelf dropdown" do
    first_shelf = @user.shelves.create!(name: "First shelf")
    second_shelf = @user.shelves.create!(name: "Second shelf")
    ActiveShelf.prepend!(user: @user, shelf: first_shelf)
    ActiveShelf.prepend!(user: @user, shelf: second_shelf)

    get contents_url

    assert_response :success
    assert_select "[data-controller='content-table-selection']"
    assert_select "thead input[type='checkbox'][data-content-table-selection-target='page']", count: 1
    assert_select "tbody input[type='checkbox'][name='content_ids[]'][form='contents-add-to-shelves-form']", count: 2
    assert_select "button.dropdown-toggle[data-bs-auto-close='false']", text: "Shelves"
    assert_select "form#contents-add-to-shelves-form[action='#{add_to_shelves_contents_path}']" do
      assert_select "input[name='shelf_ids[]']", count: 2
      assert_select "label", text: second_shelf.name
      assert_select "label", text: first_shelf.name
      assert_select "input[type='submit'][value='Add to New Shelf']:not([disabled])"
      assert_select "#contents-add-to-shelves-status[role='status']"
    end
  end

  test "issues column shows a warning for missing fields and leaves complete content blank" do
    [ @matching_content, @other_content ].each { |content| content.metadata = Metadatum.all.to_a }
    @matching_content.update_columns(description: nil, additional_notes: nil, year_of_publication: nil)
    @other_content.update_columns(additional_notes: nil, year_of_publication: nil)

    get contents_url

    assert_response :success
    assert_select "thead th[aria-sort='none']", text: "Issues" do
      assert_select "a", count: 0
    end
    assert_select "tr#contents-content-#{@matching_content.id} td" do
      assert_select "i.bi-flag-fill.text-warning[data-controller='tooltip'][data-bs-toggle='tooltip'][tabindex='0']" do |flags|
        assert_equal "Missing Fields: ", flags.first["title"]
        assert_equal "Missing Fields: ", flags.first["aria-label"]
        assert_equal issues_content_path(@matching_content), flags.first["data-tooltip-url-value"]
        assert_equal "contents-content-#{@matching_content.id}-issues-tooltip", flags.first["data-tooltip-frame-id-value"]
      end
    end
    assert_select "tr#contents-content-#{@other_content.id} td:first-of-type + td", text: ""
    assert_select "tr#contents-content-#{@other_content.id} i.bi-flag-fill", count: 0
    assert_select "turbo-frame[src*='/issues']", count: 0
  end

  test "issue filtering persists works with hidden flags and can be cleared" do
    [ @matching_content, @other_content ].each { |content| content.metadata = Metadatum.all.to_a }
    @matching_content.update_column(:description, nil)

    get table_contents_url, params: {
      columns_present: "1", columns: [ "title" ], filters: { "issues" => { "value" => "warning" } }, per_page: 20
    }

    assert_response :success
    assert_select "tbody tr", count: 1
    assert_select "tbody td", text: @matching_content.title
    assert_select "thead th", text: "Issues", count: 0
    assert_equal({ "value" => "warning" }, content_table_state.dig("filters", "issues"))

    get table_contents_url, params: { per_page: 50 }

    assert_response :success
    assert_select "tbody tr", count: 1
    get contents_url
    assert_select "#contents-filter-issues-selected i.bi-flag-fill.text-warning", count: 1
    assert_select "input[name='filters[issues][value]'][value='warning']"

    get table_contents_url, params: { clear_filters: "1" }

    assert_response :success
    assert_select "tbody tr", count: 2
    assert_empty content_table_state["filters"]
    assert_equal 50, content_table_state["per_page"]
    assert_equal [ "title" ], content_table_state["columns"]
  end

  test "issue dropdown renders flag icons and ignores invalid selections" do
    get contents_url

    assert_response :success
    assert_select "#contents-filter-issues-selected", text: "All Content"
    assert_select "[data-controller='issue-filter'] [role='option'][data-value='none']", text: "No Issues" do
      assert_select "i.bi-flag-fill", count: 0
    end
    assert_select "[role='option'][data-value='warning'] i.bi-flag-fill.text-warning", count: 1
    assert_select "[role='option'][data-value='danger'] i.bi-flag-fill.text-danger", count: 1
    assert_select "[role='option'][data-value='any']" do
      assert_select "i.bi-flag-fill.text-warning", count: 1
      assert_select "i.bi-flag-fill.text-danger", count: 1
    end

    get table_contents_url, params: { filters: { "issues" => { "value" => "invalid" } } }

    assert_response :success
    assert_select "tbody tr", count: 2
    assert_nil @user.content_table_preferences.find_by(table_key: CONTENTS_TABLE_KEY)
  end

  test "issue filters combine with search and metadata filters before pagination" do
    [ @matching_content, @other_content ].each { |content| content.metadata = Metadatum.all.to_a }
    @matching_content.update_column(:description, nil)
    11.times do |index|
      complete = create_content!(title: "River complete #{index}", display_title: "Complete #{index}", description: "Description")
      complete.metadata = Metadatum.all.to_a
      complete.update_column(:created_at, Time.current + 1.hour)
    end

    get table_contents_url, params: {
      q: "River", page: 99,
      filters: {
        "issues" => { "value" => "warning" },
        "metadata_type:#{@metadata_type.id}" => { "metadatum_ids" => [ @history.id ] }
      }
    }

    assert_response :success
    assert_select "tbody tr", count: 1
    assert_select "tbody td", text: @matching_content.title
    assert_equal 1, content_table_state["page"]

    get table_contents_url, params: { filters: { "issues" => { "value" => "none" } } }

    assert_response :success
    assert_select "tbody tr", count: 10
    assert_select "tbody td", text: @matching_content.title, count: 0
    assert_select "a.page-link[href*='page=2']"
  end

  test "libraries are optional on the content page and show each current library once" do
    library = Library.create!(name: "Health Library", user: @user)
    root = library.current_version.library_folders.create!(name: "Guides", user: @user)
    child = library.current_version.library_folders.create!(name: "First Aid", parent_folder: root, user: @user)
    [ root, child ].each { |folder| LibraryFolderContent.create!(library_folder: folder, content: @matching_content) }

    get contents_url

    assert_response :success
    assert_select "input[name='columns[]'][value='libraries']:not([checked])"
    assert_select "thead th", text: "Libraries", count: 0

    get table_contents_url, params: { columns_present: "1", columns: %w[title libraries] }

    assert_response :success
    assert_select "tr#contents-content-#{@matching_content.id} .badge[title='Library Locations: ']", count: 1, text: library.name
    assert_select "tr#contents-content-#{@other_content.id} .badge", count: 0
    assert_select "tbody turbo-frame[src]", count: 0
  end

  test "library location tooltip returns all current breadcrumbs for the selected library as escaped text" do
    library = Library.create!(name: '<b>Health</b> & "Learning"', user: @user)
    root = library.current_version.library_folders.create!(name: "Guides", user: @user)
    child = library.current_version.library_folders.create!(name: '<script>alert("test")</script>', parent_folder: root, user: @user)
    [ root, child ].each { |folder| LibraryFolderContent.create!(library_folder: folder, content: @matching_content) }

    get library_locations_content_url(@matching_content, library_id: library.id), headers: { "Turbo-Frame" => "library-locations-test" }

    assert_response :success
    assert_select "turbo-frame#library-locations-test" do |frames|
      assert_equal "Library Locations:\n• #{library.name} / Guides\n• #{library.name} / Guides / #{child.name}", frames.first.text.strip
      assert_select "b, script", count: 0
    end
  end

  test "library location tooltip excludes historical placements and handles removed placements" do
    library = Library.create!(name: "Versioned Library", user: @user)
    folder = library.current_version.library_folders.create!(name: "Guides", user: @user)
    LibraryFolderContent.create!(library_folder: folder, content: @matching_content)
    locked_version = library.current_version
    LibraryVersions::Create.call(library:, version_number: "2.0", user: @user)
    library.reload.current_version.library_folder_contents.find_by!(content: @matching_content).destroy!

    assert locked_version.library_folder_contents.exists?(content: @matching_content)
    get library_locations_content_url(@matching_content, library_id: library.id), headers: { "Turbo-Frame" => "library-locations-test" }

    assert_response :success
    assert_select "turbo-frame#library-locations-test", text: "Library Locations: No current locations."
  end

  test "library location tooltip requires authentication and authorized active records" do
    library = Library.create!(name: "Restricted Library", user: @user)
    sign_out @user
    get library_locations_content_url(@matching_content, library_id: library.id)
    assert_redirected_to new_user_session_path

    @user.update!(role: :guest)
    sign_in @user
    get library_locations_content_url(@matching_content, library_id: library.id)
    assert_response :not_found

    @user.update!(role: :volunteer)
    sign_in @user
    get library_locations_content_url(@matching_content, library_id: Library.maximum(:id) + 1)
    assert_response :not_found

    @matching_content.trash!
    sign_in @user
    get library_locations_content_url(@matching_content, library_id: library.id)
    assert_response :not_found
  end

  test "issues include hidden metadata types and safely escape their names in tooltips" do
    [ @matching_content, @other_content ].each { |content| content.metadata = Metadatum.all.to_a }
    type = MetadataType.create!(name: '<b>Audience</b> "quoted" & other', user: @user)

    get table_contents_url, params: { columns_present: "1", columns: [ "issues" ] }

    assert_response :success
    assert_select "tbody i.bi-flag-fill.text-warning", count: 2 do |flags|
      flags.each do |flag|
        assert_equal "Missing Fields: ", flag["title"]
        assert_nil flag["data-bs-html"]
      end
    end
    assert_select "tbody b, tbody script", count: 0

    get issues_content_url(@matching_content), headers: { "Turbo-Frame" => "content-issues-test" }

    assert_response :success
    assert_select "turbo-frame#content-issues-test" do |frames|
      assert_equal "Missing Fields:\n• #{type.name}", frames.first.text.strip
      assert_select "b, script", count: 0
    end
  end

  test "issues flags become dangerous immediately for missing rights metadata" do
    [ @matching_content, @other_content ].each { |content| content.metadata = Metadatum.all.to_a }
    [ "Rights holder", "Rights statement" ].each do |name|
      type = MetadataType.create!(name:, user: @user)
      value = Metadatum.create!(name: "Provided", metadata_type: type, user: @user)
      @other_content.metadata << value
    end

    get table_contents_url, params: { columns_present: "1", columns: [ "issues" ] }

    assert_response :success
    assert_select "tr#contents-content-#{@matching_content.id} i.bi-flag-fill.text-danger[title='Missing Fields: ']"
    assert_select "tr#contents-content-#{@other_content.id} i.bi-flag-fill", count: 0

    get issues_content_url(@matching_content), headers: { "Turbo-Frame" => "content-issues-test" }

    assert_response :success
    assert_select "turbo-frame#content-issues-test" do |frames|
      assert_equal "Missing Fields:\n• Rights holder\n• Rights statement", frames.first.text.strip
    end
  end

  test "issues endpoint reports current fields and ignores publication year and additional notes" do
    @matching_content.metadata = Metadatum.all.to_a
    @matching_content.update_columns(additional_notes: nil, year_of_publication: nil)

    get issues_content_url(@matching_content), headers: { "Turbo-Frame" => "content-issues-test" }

    assert_response :success
    assert_select "turbo-frame#content-issues-test", text: "Missing Fields: None"

    @matching_content.update_column(:description, " ")

    get issues_content_url(@matching_content), headers: { "Turbo-Frame" => "content-issues-test" }

    assert_response :success
    assert_select "turbo-frame#content-issues-test" do |frames|
      assert_equal "Missing Fields:\n• Description", frames.first.text.strip
    end
  end

  test "issues endpoint requires authentication and excludes inaccessible or trashed content" do
    sign_out @user
    get issues_content_url(@matching_content)
    assert_redirected_to new_user_session_path

    sign_in @user
    @user.update!(role: :guest)
    get issues_content_url(@matching_content)
    assert_response :not_found

    @user.update!(role: :volunteer)
    sign_in @user
    @matching_content.trash!
    get issues_content_url(@matching_content)
    assert_response :not_found

    sign_in @user
    get issues_content_url(id: Content.maximum(:id) + 1)
    assert_response :not_found
  end

  test "add to shelves opens the new shelf modal with the selected content when no shelves are selected" do
    assert_no_difference([ "Shelf.count", "ActiveShelf.count", "ShelfContent.count" ]) do
      post add_to_shelves_contents_url,
        params: { content_ids: [ @matching_content.id, @other_content.id, @matching_content.id ] },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end

    assert_response :success
    assert_select "turbo-stream[action='replace'][target='modal']" do
      assert_select ".modal-title", text: "New Shelf"
      assert_select "form[action='#{shelves_path}'][data-turbo-frame='modal']" do
        assert_select "input[name='return_to_contents'][value='1']"
        assert_select "input[name='content_ids[]']", count: 2
        assert_select "input[name='content_ids[]'][value='#{@matching_content.id}']"
        assert_select "input[name='content_ids[]'][value='#{@other_content.id}']"
      end
    end
  end

  test "add to a new shelf opens the modal when no content is selected" do
    post add_to_shelves_contents_url,
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_select "turbo-stream[target='modal'] template .modal-title", text: "New Shelf"
    assert_select "input[name='content_ids[]']", count: 0
  end

  test "add to shelves creates missing placements and skips existing ones" do
    first_shelf = @user.shelves.create!(name: "First shelf")
    second_shelf = @user.shelves.create!(name: "Second shelf")
    ActiveShelf.activate!(user: @user, shelf: first_shelf)
    ActiveShelf.activate!(user: @user, shelf: second_shelf)
    ShelfContent.create!(shelf: first_shelf, content: @matching_content)

    assert_difference("ShelfContent.count", 3) do
      post add_to_shelves_contents_url,
        params: {
          content_ids: [ @matching_content.id, @other_content.id ],
          shelf_ids: [ first_shelf.id, second_shelf.id ]
        },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end

    assert_response :success
    assert_equal [ @matching_content.id, @other_content.id ].sort, first_shelf.contents.ids.sort
    assert_equal [ @matching_content.id, @other_content.id ].sort, second_shelf.contents.ids.sort
    assert_select "turbo-stream[action='replace'][target='contents_table']" do
      assert_select "input[name='content_ids[]'][checked]", count: 0
    end
    assert_select "turbo-stream[action='replace'][target='contents-add-to-shelves-form']" do
      assert_select "form#contents-add-to-shelves-form"
      assert_select "input[name='shelf_ids[]'][checked]", count: 0
    end
    assert_select "turbo-stream[action='update'][target='contents-add-to-shelves-status']",
      text: /Existing placements were skipped/

    assert_no_difference("ShelfContent.count") do
      post add_to_shelves_contents_url,
        params: {
          content_ids: [ @matching_content.id, @other_content.id ],
          shelf_ids: [ first_shelf.id, second_shelf.id ]
        },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end
    assert_select "turbo-stream[action='update'][target='contents-add-to-shelves-status']",
      text: /already on the selected shelves/
  end

  test "add to shelves rejects empty stale and foreign selections" do
    active_shelf = @user.shelves.create!(name: "Active shelf")
    archived_shelf = @user.shelves.create!(name: "Archived shelf")
    foreign_user = User.create!(
      name: "Foreign User",
      email: "foreign-user@example.com",
      password: "password",
      role: :organization
    )
    foreign_shelf = foreign_user.shelves.create!(name: "Foreign shelf")
    ActiveShelf.activate!(user: @user, shelf: active_shelf)
    ActiveShelf.activate!(user: foreign_user, shelf: foreign_shelf)

    assert_no_difference("ShelfContent.count") do
      post add_to_shelves_contents_url,
        params: { content_ids: [], shelf_ids: [ active_shelf.id ] },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end
    assert_response :unprocessable_content
    assert_select "turbo-stream[target='contents-add-to-shelves-status']", text: /Select at least one/

    [ archived_shelf, foreign_shelf ].each do |invalid_shelf|
      assert_no_difference("ShelfContent.count") do
        post add_to_shelves_contents_url,
          params: { content_ids: [ @matching_content.id ], shelf_ids: [ invalid_shelf.id ] },
          headers: { "Accept" => "text/vnd.turbo-stream.html" }
      end
      assert_response :unprocessable_content
      assert_select "turbo-stream[target='contents-add-to-shelves-status']", text: /no longer active/
    end
  end

  test "add to a new shelf rejects content that is no longer available" do
    @other_content.trash!(comment: "Unavailable selection")

    [ @other_content.id, Content.maximum(:id) + 1 ].each do |unavailable_id|
      assert_no_difference([ "Shelf.count", "ActiveShelf.count", "ShelfContent.count" ]) do
        post add_to_shelves_contents_url,
          params: { content_ids: [ @matching_content.id, unavailable_id ] },
          headers: { "Accept" => "text/vnd.turbo-stream.html" }
      end

      assert_response :unprocessable_content
      assert_select "turbo-stream[target='contents-add-to-shelves-status']", text: /content items is unavailable/
      assert_select "turbo-stream[target='modal']", count: 0
    end
  end

  test "index renders table state controls" do
    get contents_url

    assert_response :success
    assert_select "h1", text: "Contents"
    assert_select "h1.title", count: 0
    assert_select "a.btn.btn-primary[data-turbo-frame='modal']", text: "New Content"
    assert_select "turbo-frame#contents_table"
    assert_select "turbo-frame#contents_table input[name='q']", count: 0
    assert_select "form[action='#{table_contents_path}'][data-turbo-frame='contents_table'] input.form-control[name='q']"
    assert_select "button.btn.btn-secondary[data-bs-toggle='offcanvas'][data-bs-target='#contents-advanced-filters']", text: "Filters"
    assert_select ".offcanvas.offcanvas-end#contents-advanced-filters"
    assert_select "#contents-advanced-filters-title.offcanvas-title", text: "Filters"
    assert_select ".offcanvas-header > button.btn-close[data-bs-dismiss='offcanvas']"
    assert_select ".offcanvas-body section h3", text: "General Filters"
    assert_select ".offcanvas-body section h3", text: "Metadata Filters"
    assert_select ".offcanvas-body section:last-of-type h3", text: "Advanced Filters"
    assert_select ".offcanvas-body section:last-of-type button.collapsed[data-bs-toggle='collapse'][data-bs-target='#contents-advanced-filters-fields'][aria-expanded='false']", text: "Advanced Filters"
    assert_select ".offcanvas-body section:last-of-type #contents-advanced-filters-fields.collapse:not(.show)"
    assert_select ".offcanvas-body input.form-control[name='filters[title][value]']"
    metadata_filter_id = "contents-filter-metadata-type-#{@metadata_type.id}"
    assert_select "##{metadata_filter_id}[data-controller='content-multi-select']" \
      "[data-content-multi-select-selection-context-value='filter']" \
      "[data-content-multi-select-allow-create-value='false']"
    assert_select "##{metadata_filter_id}-search[placeholder='Search']"
    assert_select "##{metadata_filter_id} .content-multi-select-dropdown.d-none" \
      "[data-content-multi-select-target='dropdown']" do
      assert_select "##{metadata_filter_id}-list.content-multi-select-list.list-group" \
        "[data-content-multi-select-target='list']"
    end
    assert_select "input[name='filters[metadata_type:#{@metadata_type.id}][metadatum_ids][]']", count: 0
    assert_select ".offcanvas-body section:last-of-type" do
      assert_select "input.form-control[name='filters[created_at][from]']"
      assert_select "input.form-control[name='filters[created_at][to]']"
      assert_select "input.form-control[name='filters[updated_at][from]']"
      assert_select "input.form-control[name='filters[updated_at][to]']"
      assert_select "input.form-control[name='filters[description][value]']"
      assert_select "input.form-control[type='text'][name='filters[additional_notes][value]']"
    end
    assert_select ".offcanvas-body input.btn.btn-primary[type='submit'][value='Apply Filters']", count: 1
    assert_select ".offcanvas-body button.btn.btn-secondary[name='clear_filters']", text: "Clear Filters"
    assert_select "turbo-frame#contents_table .table-responsive > table.table.table-striped.align-middle"
    assert_select "turbo-frame#contents_table .row.align-items-center form[action='#{table_contents_path}']" do
      assert_select "select.form-select[name='per_page']"
    end
    assert_select "turbo-frame#contents_table .row.align-items-center > .col-auto.ms-auto form.d-flex.align-items-center"
    assert_select "thead tr th:last-child.content-table-actions", text: "Actions"
    assert_select "tbody tr .content-table-actions" do
      assert_select "a[aria-label^='Preview '][data-turbo-frame='modal'] i.bi.bi-eye[aria-hidden='true']", minimum: 1
      assert_select "a[aria-label^='Edit '][data-turbo-frame='modal'] i.bi.bi-pencil-square[aria-hidden='true']", minimum: 1
      assert_select "svg", count: 0
    end
  end

  test "organization users see previews but not edit actions" do
    @user.update!(role: :organization)

    get contents_url

    assert_response :success
    assert_select "thead tr th:last-child.content-table-actions", text: "Actions"
    assert_select "a[aria-label^='Preview '] i.bi.bi-eye", count: 2
    assert_select "a[aria-label^='Edit ']", count: 0
  end

  test "show renders PDF audio and video previews in the modal" do
    audio = create_content!(
      title: "Audio preview",
      display_title: "Audio display",
      description: "Audio description",
      filename: "audio-preview.mp3",
      content_type: "audio/mpeg",
      bytes: "audio preview bytes"
    )
    video = create_content!(
      title: "Video preview",
      display_title: "Video display",
      description: "Video description",
      filename: "video-preview.mp4",
      content_type: "video/mp4",
      bytes: "video preview bytes"
    )

    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS
    assert_response :success
    assert_select "turbo-frame#modal .modal-title", text: @matching_content.title
    assert_select ".modal-header input[data-controller='content-preview-selection']", count: 0
    assert_select ".modal-dialog.modal-nearly-fullscreen.content-edit-dialog.content-view-dialog"
    assert_select ".modal-content" do
      assert_select "> .modal-body .content-edit-layout.content-view-layout" do
        assert_select ".content-view-details-pane fieldset.content-view-details[disabled][aria-label='Content Details']" do
          assert_select "input#content-view-title[disabled][value='#{@matching_content.title}']"
          assert_select "input#content-view-display-title[disabled][value='#{@matching_content.display_title}']"
          assert_select "textarea#content-view-description[disabled]", text: @matching_content.description
          assert_select "input#content-view-year-of-publication[disabled][value='#{@matching_content.year_of_publication}']"
          assert_select "input#content-view-filename[disabled][value='#{@matching_content.file.filename}']"
          assert_select "div[id='multiSelectFor=#{@metadata_type.id}']" do
            assert_select "label.form-label-sm", text: @metadata_type.name
            assert_select "#metadataInput_#{@metadata_type.id}_container.form-control" do
              assert_select "#metadatum_badge_span_#{@history.id}.badge.text-bg-primary", text: @history.name
            end
          end
        end
        assert_select ".content-view-preview iframe.content-preview-pdf[src*='/rails/active_storage/blobs/']", count: 1
      end
      assert_select "> .modal-footer", count: 1 do
        assert_select "button[data-bs-dismiss='modal']", text: "Close"
      end
      assert_select ".modal-body .modal-footer", count: 0
    end

    get content_url(audio), headers: TURBO_FRAME_HEADERS
    assert_select ".content-view-preview audio.content-preview-audio[controls] source[type='audio/mpeg'][src*='/rails/active_storage/blobs/']", count: 1

    get content_url(video), headers: TURBO_FRAME_HEADERS
    assert_select ".content-view-preview video.content-preview-video[controls] source[type='video/mp4'][src*='/rails/active_storage/blobs/']", count: 1
  end

  test "preview navigation follows the current ordered page and stops at its boundaries" do
    @matching_content.update!(title: "Alpha preview")
    @other_content.update!(title: "Bravo preview")

    get table_contents_url, params: {
      q: "preview",
      sort_column: "title",
      sort_state: "default"
    }

    preview_links = css_select("tbody a[aria-label^='Preview ']")
    assert_equal 2, preview_links.size

    get preview_links.first["href"], headers: TURBO_FRAME_HEADERS
    assert_select ".modal-title", text: @matching_content.title
    assert_select ".modal-header > .d-flex.align-items-center.gap-2" do
      assert_select "input.form-check-input[type='checkbox'][value='#{@matching_content.id}'][aria-label='Select #{@matching_content.title}']" \
        "[data-controller='content-preview-selection']" \
        "[data-content-preview-selection-content-id-value='#{@matching_content.id}']" \
        "[data-content-preview-selection-table-id-value='contents_table'] + h1.modal-title",
        text: @matching_content.title
    end
    assert_select "button[disabled]", text: "Previous"
    next_link = css_select("a").find { |link| link.text.strip == "Next" }
    assert next_link

    get next_link["href"], headers: TURBO_FRAME_HEADERS
    assert_select ".modal-title", text: @other_content.title
    assert_select "a", text: "Previous"
    assert_select "button[disabled]", text: "Next"
  end

  test "preview navigation does not cross a Pagy page" do
    create_paginated_contents!(9)

    get table_contents_url, params: { page: 2 }

    preview_link = css_select("tbody a[aria-label^='Preview ']").first
    assert preview_link
    assert_select "tbody tr", count: 1

    get preview_link["href"], headers: TURBO_FRAME_HEADERS
    assert_select "button[disabled]", text: "Previous"
    assert_select "button[disabled]", text: "Next"
  end

  test "preview ignores navigation signed for another user or changed by the client" do
    token = ContentTables::PageNavigation.token_for(
      user: @user,
      records: [ @matching_content, @other_content ],
      table_id: "contents_table"
    )

    get content_url(@matching_content, navigation: "#{token}changed"), headers: TURBO_FRAME_HEADERS
    assert_select "button[disabled]", text: "Previous"
    assert_select "button[disabled]", text: "Next"
    assert_select "input[data-controller='content-preview-selection']", count: 0

    other_user = User.create!(
      name: "Preview User",
      email: "preview-user@example.com",
      password: "password",
      role: :organization
    )
    sign_in other_user
    get content_url(@matching_content, navigation: token), headers: TURBO_FRAME_HEADERS
    assert_select "button[disabled]", text: "Previous"
    assert_select "button[disabled]", text: "Next"
    assert_select "input[data-controller='content-preview-selection']", count: 0
  end

  test "view modal offers edit according to permissions next to trash" do
    @user.update!(role: :intern_plus)
    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS
    assert_select ".modal-footer > div.d-flex" do
      assert_select "a", text: "Trash"
      assert_select "a[href='#{edit_content_path(@matching_content, return_to_view: '1')}'][data-turbo-frame='modal']", text: "Edit"
    end

    @user.update!(role: :volunteer)
    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS
    assert_select ".modal-footer a", text: "Edit"
    assert_select ".modal-footer a", text: "Trash", count: 0

    @user.update!(role: :organization)
    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS
    assert_select ".modal-footer a", text: "Edit", count: 0
    get edit_content_url(@matching_content, return_to_view: "1"), headers: TURBO_FRAME_HEADERS
    assert_redirected_to root_path
  end

  test "editing from view preserves the return path through validation and update" do
    token = ContentTables::PageNavigation.token_for(
      user: @user,
      records: [ @matching_content, @other_content ],
      table_id: "contents_table"
    )
    view_path = content_path(@matching_content, navigation: token)

    get edit_content_url(@matching_content, return_to_view: "1", navigation: token), headers: TURBO_FRAME_HEADERS
    assert_select "input[type='hidden'][name='return_to_view'][value='1']"
    assert_select "input[type='hidden'][name='navigation'][value='#{token}']"
    assert_select "a[href='#{view_path}'][data-turbo-frame='modal']", text: "Cancel"
    assert_select ".modal-header a.btn-close[href='#{view_path}'][data-turbo-frame='modal']"

    patch content_url(@matching_content), params: {
      return_to_view: "1", navigation: token, content: { title: "" }
    }, headers: TURBO_STREAM_HEADERS
    assert_response :unprocessable_content
    assert_select ".alert.alert-danger"
    assert_select "input[name='return_to_view'][value='1']"
    assert_select "input[name='navigation'][value='#{token}']"
    assert_select "a[href='#{view_path}']", text: "Cancel"

    notes = "Updated view notes.\nSecond line."
    patch content_url(@matching_content), params: {
      return_to_view: "1", navigation: token,
      content: { title: "Updated view title", description: "Updated view description", additional_notes: notes }
    }, headers: TURBO_STREAM_HEADERS
    assert_response :success
    assert_equal "Updated view title", @matching_content.reload.title
    assert_equal notes, @matching_content.additional_notes
    assert_select "turbo-stream[action='refresh']", count: 0
    assert_select "turbo-stream[action='replace'][target='modal'] template turbo-frame#modal" do
      assert_select ".modal-title", text: "Updated view title"
      assert_select "textarea#content-view-description[disabled]", text: "Updated view description"
      assert_select "textarea#content-view-additional-notes[disabled]", text: notes
      assert_select "a[href='#{content_path(@other_content, navigation: token)}']", text: "Next"
    end
  end

  test "draft button is hidden without owned drafts and always opens the list when drafts exist" do
    foreign_user = User.create!(name: "Other author", email: "other-author@example.com", password: "password", role: :admin)
    foreign_user.content_drafts.create!(form_data: { title: "Private draft" })

    get contents_url
    assert_select "#contents-draft-button[hidden]"
    assert_select "a", text: "View Drafts", count: 0

    draft = @user.content_drafts.create!(form_data: { title: "My draft" })
    get contents_url
    assert_select "#contents-draft-button a[href='#{drafts_contents_path}'][data-turbo-frame='modal']", text: "View Drafts"
    assert_select "#contents-draft-button + a[href='#{new_content_path}']", text: "New Content"
    assert_select "a", text: "View Draft", count: 0

    get drafts_contents_url, headers: TURBO_FRAME_HEADERS
    assert_response :success
    assert_select ".list-group-item", count: 1
    assert_select "a[href='#{new_content_path(draft_id: draft.id)}'] span", text: "My draft"
    assert_select ".list-group-item", text: /Private draft/, count: 0
  end

  test "draft list orders by saved time and id and renders label fallbacks and escaped error tooltips" do
    title_draft = @user.content_drafts.create!(form_data: { title: "Title label" })
    title_draft.file.attach(@matching_content.file.blob)
    file_draft = @user.content_drafts.create!(form_data: { title: " " })
    file_draft.file.attach(@other_content.file.blob)
    date_draft = @user.content_drafts.create!(submission_errors: [ "Title can't be blank", '<script>alert("error")</script>' ])
    saved_at = Time.zone.local(2026, 10, 14, 12)
    [ title_draft, file_draft ].each { |draft| draft.update_columns(updated_at: saved_at) }
    date_draft.update_columns(updated_at: saved_at + 1.minute)

    get drafts_contents_url, headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_equal [ date_draft, file_draft, title_draft ].map { |draft| "content_draft_#{draft.id}" },
      css_select(".list-group-item").map { |item| item["id"] }
    assert_select "#content_draft_#{title_draft.id} a span", text: "Title label"
    assert_select "#content_draft_#{file_draft.id} a span", text: @other_content.file.filename.to_s
    assert_select "#content_draft_#{date_draft.id} a span", text: I18n.l(date_draft.updated_at, format: :long)
    assert_select "#content_draft_#{date_draft.id} a > i.bi-exclamation-triangle-fill.text-danger + span"
    assert_select "i[data-controller='tooltip'][data-bs-toggle='tooltip']" do |icons|
      assert_equal "Draft Saved With Submission Errors: #{date_draft.submission_errors.to_sentence}", icons.first["title"]
    end
    assert_select ".list-group script", count: 0
    assert_select ".list-group-item > form[data-turbo-confirm='Delete this draft? This cannot be undone.'] button.text-danger[aria-label='Delete Draft'] i.bi-trash-fill", count: 3
    assert_select ".list-group-item a form", count: 0
  end

  test "manual save accepts incomplete fields and prefills the same full page form" do
    foreign_id = @user.id + 1
    assert_no_difference("Content.count") do
      assert_difference("ContentDraft.count", 1) do
        post save_draft_contents_url, params: {
          content: {
            title: "Partial content", display_title: "", description: "Notes", year_of_publication: "2025",
            additional_notes: "Draft notes", metadatum_ids: [ @history.id ], user_id: foreign_id
          },
          submission_errors: [ "Untrusted errors" ]
        }
      end
    end

    draft = @user.content_drafts.sole
    refute_equal foreign_id, draft.user_id
    assert_empty draft.submission_errors
    assert_equal "2025", draft.form_data["year_of_publication"]
    assert_equal "Draft notes", draft.form_data["additional_notes"]
    assert_redirected_to new_content_path(draft_id: draft.id)
    follow_redirect!
    assert_response :success
    assert_select ".alert.alert-success", text: "Draft was saved."
    assert_select "input[name='draft_id'][value='#{draft.id}']"
    assert_select "input#content_title[value='Partial content']"
    assert_select "input#content_display_title[value='']"
    assert_select "textarea#content_description", text: "Notes"
    assert_select "textarea#content_additional_notes", text: "Draft notes"
    assert_select "input#content_year_of_publication[value='2025']"
    assert_select "input[name='content[metadatum_ids][]'][value='#{@history.id}'][checked]"
    assert_select "button[formaction='#{save_draft_contents_path}'][formnovalidate]", text: "Save as Draft"
  end

  test "manual modal save updates one draft clears its errors and refreshes the button without closing the form" do
    draft = @user.content_drafts.create!(
      form_data: { title: "Original", metadatum_ids: [ @history.id ] },
      submission_errors: [ "Description can't be blank" ]
    )
    draft.file.attach(@matching_content.file.blob)

    assert_no_difference([ "ContentDraft.count", "Content.count" ]) do
      post save_draft_contents_url,
        params: { draft_id: draft.id, content: { title: "Updated draft", description: "" } },
        headers: TURBO_STREAM_HEADERS
    end

    assert_response :success
    assert_empty draft.reload.submission_errors
    assert_equal [], draft.form_data["metadatum_ids"]
    assert_equal "Updated draft", draft.form_data["title"]
    assert_equal @matching_content.file.blob, draft.file.blob
    assert_select "turbo-stream[action='replace'][target='modal'] template .modal[data-modal-preserve-value='true']" do
      assert_select ".alert.alert-success[role='status']", text: "Draft was saved."
      assert_select ".alert.alert-danger", count: 0
      assert_select "input[name='draft_id'][value='#{draft.id}']"
      assert_select "[data-content-file-upload-target='status']", text: /Saved File:/
    end
    assert_select "turbo-stream[target='contents-draft-button'] template a", text: "View Drafts"
  end

  test "raw uploads survive manual saves and failed submissions" do
    post save_draft_contents_url, params: {
      content: { title: "", file: fixture_file_upload("library_asset.png", "image/png") }
    }, as: :multipart
    draft = @user.content_drafts.sole
    assert_equal file_fixture("library_asset.png").binread, draft.file.download

    get new_content_url(draft_id: draft.id), headers: TURBO_FRAME_HEADERS
    assert_select "input[type='hidden'][name='content[file]'][value='#{draft.file.blob.signed_id}']"
    assert_select "[data-content-file-upload-target='status']", text: "Saved File: library_asset.png"

    assert_no_difference("ContentDraft.count") do
      post contents_url, params: {
        draft_id: draft.id,
        content: { title: "", file: fixture_file_upload("document.pdf", "application/pdf") }
      }, as: :multipart
    end
    assert_response :unprocessable_content
    assert_equal file_fixture("document.pdf").binread, draft.reload.file.download
    assert_includes draft.submission_errors, "Title can't be blank"
    assert_select "input[type='hidden'][name='content[file]'][value='#{draft.file.blob.signed_id}']"
  end

  test "failed submissions automatically save and repeatedly update the same draft" do
    assert_difference("ContentDraft.count", 1) do
      post contents_url,
        params: { content: { title: "Failed draft", metadatum_ids: [ @history.id ] } },
        headers: TURBO_STREAM_HEADERS
    end
    assert_response :unprocessable_content
    draft = @user.content_drafts.sole
    assert_includes draft.submission_errors, "Description can't be blank"
    assert_select "input[name='draft_id'][value='#{draft.id}']"
    assert_select ".alert.alert-danger", text: /Your form was saved as a draft/
    assert_select "turbo-stream[target='contents-draft-button'] template a", text: "View Drafts"

    assert_no_difference("ContentDraft.count") do
      post contents_url,
        params: { draft_id: draft.id, content: { title: "Second attempt", description: "Now filled" } },
        headers: TURBO_STREAM_HEADERS
    end
    assert_response :unprocessable_content
    assert_equal "Second attempt", draft.reload.form_data["title"]
    refute_includes draft.submission_errors, "Description can't be blank"
    assert_equal [], draft.form_data["metadatum_ids"]

    get new_content_url(draft_id: draft.id), headers: TURBO_FRAME_HEADERS
    assert_select "input#content_title[value='Second attempt']"
    assert_select ".alert.alert-danger", text: /Display title can't be blank/
  end

  test "automatic drafts retain files that fail content validation" do
    assert_no_difference("Content.count") do
      post contents_url, params: {
        content: { title: "Invalid file draft", file: fixture_file_upload("library_asset.png", "image/png") }
      }, as: :multipart
    end

    assert_response :unprocessable_content
    draft = @user.content_drafts.sole
    assert_includes draft.submission_errors, "File must be a supported file type"
    assert_equal file_fixture("library_asset.png").binread, draft.file.download
    assert_select "input[type='hidden'][name='content[file]'][value='#{draft.file.blob.signed_id}']"
  end

  test "successful content submission consumes the draft and preserves its published upload" do
    post save_draft_contents_url, params: {
      content: { title: "Publication draft", file: fixture_file_upload("document.pdf", "application/pdf") }
    }, as: :multipart
    draft = @user.content_drafts.sole
    blob = draft.file.blob

    assert_difference("Content.count", 1) do
      assert_difference("ContentDraft.count", -1) do
        perform_enqueued_jobs do
          post contents_url, params: {
            draft_id: draft.id,
            content: {
              title: "Published draft", display_title: "Published display", description: "Published description",
              additional_notes: "Published notes"
            }
          }, headers: TURBO_STREAM_HEADERS
        end
      end
    end
    assert_response :success
    assert_select "turbo-stream[action='refresh']"
    published = Content.find_by!(title: "Published draft")
    assert_equal "Published notes", published.additional_notes
    assert_equal blob, published.file.blob
    assert_equal file_fixture("document.pdf").binread, published.file.download
  end

  test "deleting a draft updates the open list and hides the button after the last deletion" do
    first = @user.content_drafts.create!(form_data: { title: "Delete first" })
    last = @user.content_drafts.create!(form_data: { title: "Keep last" })

    assert_difference("ContentDraft.count", -1) do
      delete destroy_draft_contents_url(draft_id: first.id), headers: TURBO_STREAM_HEADERS
    end
    assert_response :success
    assert_select "turbo-stream[target='modal'] template .list-group-item", count: 1
    assert_select "turbo-stream[target='modal'] template .modal[data-modal-preserve-value='true']"
    assert_select "turbo-stream[target='contents-draft-button'] template a", text: "View Drafts"

    delete destroy_draft_contents_url(draft_id: last.id), headers: TURBO_STREAM_HEADERS
    assert_response :success
    assert_select "turbo-stream[target='modal'] template", text: /No saved drafts/
    assert_select "turbo-stream[target='contents-draft-button'] template #contents-draft-button[hidden]"
  end

  test "draft routes enforce ownership even for admins" do
    draft = @user.content_drafts.create!(form_data: { title: "Private draft" })
    other_user = User.create!(name: "Other user", email: "draft-other@example.com", password: "password", role: :volunteer)
    sign_in other_user

    [ :volunteer, :admin ].each do |role|
      other_user.update!(role:)
      get drafts_contents_url, headers: TURBO_FRAME_HEADERS
      assert_response :success
      assert_select ".list-group-item", count: 0
      get new_content_url(draft_id: draft.id)
      assert_response :not_found
      assert_no_difference([ "Content.count", "ContentDraft.count" ]) do
        post save_draft_contents_url, params: { draft_id: draft.id, content: { title: "Tampered" } }
        assert_response :not_found
        post contents_url, params: { draft_id: draft.id, content: { title: "Tampered" } }
        assert_response :not_found
        delete destroy_draft_contents_url(draft_id: draft.id)
        assert_response :not_found
      end
    end
    assert_equal "Private draft", draft.reload.form_data["title"]
  end

  test "users without content creation permission cannot save drafts" do
    @user.update!(role: :organization)
    assert_no_difference("ContentDraft.count") do
      post save_draft_contents_url, params: { content: { title: "Not permitted" } }
    end
    assert_redirected_to root_path
  end

  test "new renders a Bootstrap content form" do
    get new_content_url

    assert_response :success
    assert_select "h1", text: "New Content"
    assert_select "h1.title", count: 0
    assert_select "form[action='#{contents_path}'][method='post'][data-turbo-frame='_top'][data-controller='content-file-upload']" do
      assert_select "label.form-label[for='content_title']", text: "Title"
      assert_select "input.form-control#content_title[name='content[title]']"
      assert_select "textarea.form-control#content_description[name='content[description]']"
      assert_select "input[type='file'][name='content[file]'][accept='application/pdf,audio/mpeg,video/mp4,.pdf,.mp3,.mp4'][data-action='change->content-file-upload#upload']"
      assert_select "input.btn.btn-primary[type='submit'][data-content-file-upload-target='submit']"
      assert_select "a.btn.btn-secondary[href='#{contents_path}']", text: "Cancel"
    end
  end

  test "edit prefills content and metadata while hiding the file picker below delete level" do
    @matching_content.metadata << @science

    get edit_content_url(@matching_content), headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_select "turbo-frame#modal .modal-title", text: "Edit Content"
    assert_select ".modal-dialog.modal-nearly-fullscreen.content-edit-dialog"
    assert_select ".content-edit-layout[data-controller='content-preview']" do |layouts|
      assert_includes layouts.first["data-action"], "content-file-upload:preview->content-preview#show"
      assert_includes layouts.first["data-action"], "content-file-upload:preview-reset->content-preview#reset"
      assert_select ".content-edit-form"
      assert_select ".content-edit-preview[aria-label='Content Preview'][data-content-preview-target='container'] iframe.content-preview-pdf[src*='/rails/active_storage/blobs/']", count: 1
    end
    assert_select "form[action='#{content_path(@matching_content)}'][data-turbo-frame='modal']" do
      assert_select "input[name='content[title]'][value='#{@matching_content.title}']"
      assert_select "textarea[name='content[description]']", text: @matching_content.description
      assert_select "textarea[name='content[additional_notes]']", text: @matching_content.additional_notes
      assert_select "#content-form-metadata-type-#{@metadata_type.id}-metadatum-#{@history.id}-badge", text: @history.name
      assert_select "#content-form-metadata-type-#{@metadata_type.id}-metadatum-#{@science.id}-badge", text: @science.name
      assert_select "input[type='file'][name='content[file]']", count: 0
    end
  end

  test "edit renders audio and video previews in the right pane" do
    audio = create_content!(
      title: "Editable audio",
      display_title: "Editable audio display",
      description: "Editable audio description",
      filename: "editable-audio.mp3",
      content_type: "audio/mpeg",
      bytes: "editable audio bytes"
    )
    video = create_content!(
      title: "Editable video",
      display_title: "Editable video display",
      description: "Editable video description",
      filename: "editable-video.mp4",
      content_type: "video/mp4",
      bytes: "editable video bytes"
    )

    get edit_content_url(audio), headers: TURBO_FRAME_HEADERS
    assert_select ".content-edit-preview audio.content-preview-audio[controls] source[type='audio/mpeg']", count: 1

    get edit_content_url(video), headers: TURBO_FRAME_HEADERS
    assert_select ".content-edit-preview video.content-preview-video[controls] source[type='video/mp4']", count: 1
  end

  test "intern plus edit shows an optional Choose New File picker" do
    @user.update!(role: :intern_plus)

    get edit_content_url(@matching_content), headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_select "label[for='content_file']", text: "Choose New File"
    assert_select "input#content_file[type='file'][name='content[file]']"
    assert_select "[data-content-file-upload-required-value='false']"
    assert_select "[data-content-file-upload-target='status']", text: /Current File:/
  end

  test "update changes content fields and keeps the current file when no file is submitted" do
    original_blob = @matching_content.file.blob

    patch content_url(@matching_content), params: {
      content: {
        title: "Updated title",
        display_title: "Updated display",
        description: "Updated description",
        metadatum_ids: [ @science.id ]
      }
    }

    assert_redirected_to contents_path
    @matching_content.reload
    assert_equal "Updated title", @matching_content.title
    assert_equal [ @science.id ], @matching_content.metadatum_ids
    assert_equal original_blob, @matching_content.file.blob
  end

  test "volunteers and interns can edit their own content but cannot edit another users content" do
    author = User.create!(name: "Content author", email: "content-author@example.com", password: "password", role: :volunteer)
    @other_content.update!(user: author)
    original_attributes = @other_content.attributes
    original_metadata_ids = @other_content.metadatum_ids

    %i[volunteer intern].each do |role|
      @user.update!(role:)

      get edit_content_url(@matching_content), headers: TURBO_FRAME_HEADERS
      assert_response :success
      patch content_url(@matching_content), params: { content: { description: "Own edit by #{role}" } }
      assert_redirected_to contents_path
      assert_equal "Own edit by #{role}", @matching_content.reload.description

      get edit_content_url(@other_content), headers: TURBO_FRAME_HEADERS
      assert_redirected_to root_path
      patch content_url(@other_content), params: {
        content: { title: "Unauthorized edit", metadatum_ids: [ @history.id ], user_id: @user.id }
      }
      assert_redirected_to root_path
      assert_equal original_attributes, @other_content.reload.attributes
      assert_equal original_metadata_ids, @other_content.metadatum_ids

      get contents_url
      assert_response :success
      assert_select "a[href='#{edit_content_path(@matching_content)}']"
      assert_select "a[href='#{edit_content_path(@other_content)}']", count: 0
      get content_url(@other_content), headers: TURBO_FRAME_HEADERS
      assert_response :success
      assert_select ".modal-footer a", text: "Edit", count: 0
    end
  end

  test "intern plus and admins can edit another users content" do
    author = User.create!(name: "Content author", email: "content-author@example.com", password: "password", role: :volunteer)
    @other_content.update!(user: author)

    %i[intern_plus admin].each do |role|
      @user.update!(role:)
      get edit_content_url(@other_content), headers: TURBO_FRAME_HEADERS
      assert_response :success
      patch content_url(@other_content), params: { content: { description: "Edit by #{role}" } }
      assert_redirected_to contents_path
      assert_equal "Edit by #{role}", @other_content.reload.description
      assert_equal author.id, @other_content.user_id
    end
  end

  test "invalid modal update rerenders the edit modal with errors" do
    patch content_url(@matching_content),
      params: { content: { title: "", description: "" } },
      headers: TURBO_STREAM_HEADERS

    assert_response :unprocessable_content
    assert_select "turbo-stream[action='replace'][target='modal'] template turbo-frame#modal" do
      assert_select ".modal-title", text: "Edit Content"
      assert_select ".alert.alert-danger", text: /prevented this content from being saved/
    end
  end

  test "file validation and replacement require delete-level permission" do
    assert_no_difference("ActiveStorage::Blob.count") do
      post validate_file_content_url(@matching_content), params: {
        file: Rack::Test::UploadedFile.new(
          StringIO.new("replacement bytes"),
          "application/pdf",
          original_filename: "replacement.pdf"
        )
      }, as: :multipart
    end
    assert_redirected_to root_path

    original_blob = @matching_content.file.blob
    patch content_url(@matching_content), params: {
      content: { file: @other_content.file.blob.signed_id }
    }
    assert_redirected_to root_path
    assert_equal original_blob, @matching_content.reload.file.blob
  end

  test "intern plus can validate and replace an existing file" do
    @user.update!(role: :intern_plus)
    original_blob = @matching_content.file.blob

    post validate_file_content_url(@matching_content), params: {
      file: Rack::Test::UploadedFile.new(
        StringIO.new("replacement file bytes"),
        "application/pdf",
        original_filename: "replacement.pdf"
      )
    }, as: :multipart

    assert_response :success
    signed_id = response.parsed_body.fetch("signed_id")
    assert_equal original_blob, @matching_content.reload.file.blob

    patch content_url(@matching_content), params: {
      content: { file: signed_id }
    }

    assert_redirected_to contents_path
    assert_equal "replacement.pdf", @matching_content.reload.file.filename.to_s
    refute_equal original_blob, @matching_content.file.blob
  end

  test "new renders a form targeting the modal when requested in the modal frame" do
    get new_content_url, headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_select "turbo-frame#modal form[data-turbo-frame='modal']"
  end

  test "invalid modal submission rerenders errors inside the modal" do
    assert_no_difference("Content.count") do
      post contents_url,
        params: { content: { title: "", display_title: "", description: "" } },
        headers: TURBO_STREAM_HEADERS
    end

    assert_response :unprocessable_content
    assert_select "turbo-stream[action='replace'][target='modal'] template turbo-frame#modal" do
      assert_select ".alert.alert-danger", text: /prevented this content from being saved/
      assert_select "form[data-turbo-frame='modal']"
    end
  end

  test "validate file uploads a supported file and returns its signed id" do
    assert_difference("ActiveStorage::Blob.count", 1) do
      post validate_file_contents_url, params: {
        file: Rack::Test::UploadedFile.new(
          StringIO.new("PDF contents"),
          "application/pdf",
          original_filename: "document.pdf"
        )
      }, as: :multipart
    end

    assert_response :success
    response_body = response.parsed_body
    blob = ActiveStorage::Blob.find_signed!(response_body.fetch("signed_id"))
    assert_equal "document.pdf", response_body.fetch("filename")
    assert_equal "document.pdf", blob.filename.to_s
    assert ActiveStorage::Blob.unattached.exists?(blob.id)
  end

  test "validate file returns model errors and purges an unsupported file" do
    assert_no_difference("ActiveStorage::Blob.count") do
      post validate_file_contents_url, params: {
        file: fixture_file_upload("library_asset.png", "image/png")
      }, as: :multipart
    end

    assert_response :unprocessable_content
    assert_includes response.parsed_body.fetch("errors"), "must be a supported file type"
  end

  test "validate file returns duplicate filename and checksum model errors" do
    existing_file = @matching_content.file.blob

    assert_no_difference("ActiveStorage::Blob.count") do
      post validate_file_contents_url, params: {
        file: Rack::Test::UploadedFile.new(
          StringIO.new(existing_file.download),
          existing_file.content_type,
          original_filename: existing_file.filename.to_s.upcase
        )
      }, as: :multipart
    end

    assert_response :unprocessable_content
    errors = response.parsed_body.fetch("errors")
    assert_includes errors, "File already exists with title: #{@matching_content.title}"
    assert_includes errors, "A file with the same filename already exists with title: #{@matching_content.title}"
  end

  test "validate file requires create permission" do
    @user.update!(role: :guest)

    assert_no_difference("ActiveStorage::Blob.count") do
      post validate_file_contents_url, params: {
        file: Rack::Test::UploadedFile.new(
          StringIO.new("PDF contents"),
          "application/pdf",
          original_filename: "document.pdf"
        )
      }, as: :multipart
    end

    assert_redirected_to root_path
  end

  test "create accepts a validated signed blob and preserves it after other validation errors" do
    post validate_file_contents_url, params: {
      file: Rack::Test::UploadedFile.new(
        StringIO.new("PDF contents"),
        "application/pdf",
        original_filename: "document.pdf"
      )
    }, as: :multipart
    signed_id = response.parsed_body.fetch("signed_id")

    post contents_url, params: {
      content: {
        title: "",
        display_title: "Uploaded display title",
        description: "Uploaded description",
        file: signed_id
      }
    }

    assert_response :unprocessable_content
    assert_select "input[type='hidden'][name='content[file]'][value='#{signed_id}']"

    assert_difference("Content.count", 1) do
      post contents_url, params: {
        content: {
          title: "Signed upload",
          display_title: "Uploaded display title",
          description: "Uploaded description",
          file: signed_id
        }
      }
    end

    assert_redirected_to contents_path
    assert_equal "document.pdf", Content.find_by!(title: "Signed upload").file.filename.to_s
  end

  test "new lists metadata types in display order" do
    earlier_type = MetadataType.create!(name: "Audience", order: 0, user: @user)

    get new_content_url

    labels = css_select("[data-controller='content-multi-select'] > label").map(&:text)
    assert_equal MetadataType.in_display_order.pluck(:name), labels
    assert_operator labels.index(earlier_type.name), :<, labels.index(@metadata_type.name)
  end

  test "new renders metadata search groups without selecting every available value" do
    get new_content_url

    assert_response :success
    assert_select "[data-controller='content-multi-select'][data-content-multi-select-type-value='#{@metadata_type.id}']"
    assert_select "input[name='content[metadatum_ids][]']", count: 0
  end

  test "failed create restores the selected metadata badges" do
    post contents_url, params: {
      content: {
        title: "",
        display_title: "",
        description: "",
        metadatum_ids: [ @history.id ]
      }
    }

    assert_response :unprocessable_content
    component_id = "content-form-metadata-type-#{@metadata_type.id}"
    assert_select "##{component_id}-metadatum-#{@history.id}-badge", text: @history.name
    assert_select "input##{component_id}-metadatum-#{@history.id}[checked][value='#{@history.id}']"
    assert_select "##{component_id}-metadatum-#{@science.id}-badge", count: 0
  end

  test "metadata search returns matching values and marks selected values active" do
    component_id = "test-content-metadata-type-#{@metadata_type.id}"
    get search_contents_url,
      params: {
        target: "#{component_id}-list",
        metadata_type_id: @metadata_type.id,
        component_id:,
        selection_context: "content",
        allow_create: "1",
        search: "Hist",
        selected_ids: @history.id.to_s,
        metadatum_count: 10
      },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_select "turbo-stream[action='update'][target='#{component_id}-list']"
    assert_select "button##{component_id}-selector-#{@history.id}.active", text: @history.name
    assert_select "button", text: @science.name, count: 0
    assert_select "button.list-group-item-success", text: /Add.*Hist/
  end

  test "permitted table users can search filter metadata without a creation action" do
    @history.update!(under_review: true)
    component_id = "contents-filter-metadata-type-#{@metadata_type.id}"

    %i[organization volunteer intern intern_plus admin].each do |role|
      @user.update!(role:)
      get search_contents_url,
        params: {
          target: "#{component_id}-list",
          metadata_type_id: @metadata_type.id,
          component_id:,
          selection_context: "filter",
          allow_create: "0",
          search: "Hist",
          selected_ids: "",
          metadatum_count: 10
        },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }

      assert_response :success
      assert_select "button##{component_id}-selector-#{@history.id}", text: @history.name
      assert_select "button.list-group-item-success", count: 0
    end

    @user.update!(role: :organization)
    get add_existing_metadatum_contents_url,
      params: {
        target: "#{component_id}-badges",
        metadata_type_id: @metadata_type.id,
        metadatum_id: @history.id,
        component_id:,
        selection_context: "filter"
      },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_select "turbo-stream[action='append'][target='#{component_id}-badges']"
    assert_select "input[name='filters[metadata_type:#{@metadata_type.id}][metadatum_ids][]']" \
      "[value='#{@history.id}'][checked]"
  end

  test "authorized users can add and select a new metadatum" do
    component_id = "content-form-metadata-type-#{@metadata_type.id}"
    assert_difference "Metadatum.count", 1 do
      post add_new_metadatum_contents_url,
        params: {
          target: "#{component_id}-badges",
          metadata_type_id: @metadata_type.id,
          component_id:,
          selection_context: "content",
          name: "  Geography  "
        },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end

    assert_response :success
    metadatum = Metadatum.find_by!(name: "Geography")
    assert metadatum.under_review?
    assert_select "turbo-stream[action='append'][target='#{component_id}-badges']"
    assert_select "##{component_id}-metadatum-#{metadatum.id}-badge", text: metadatum.name
  end

  test "table action renders only the contents table frame" do
    get table_contents_url, params: { q: "river" }

    assert_response :success
    assert_select "turbo-frame#contents_table"
    assert_select "button", text: "Advanced Filters", count: 0
    assert_includes @response.body, @matching_content.title
    refute_includes @response.body, @other_content.title
  end

  test "per page persists after search update" do
    11.times do |index|
      create_content!(
        title: "River Extra #{index}",
        display_title: "Extra #{index}",
        description: "Hydrology field notes"
      )
    end

    get table_contents_url, params: { per_page: 20 }
    get table_contents_url, params: { q: "River" }

    assert_response :success
    assert_select "tbody tr", 12
  end

  test "columns persist after per page update" do
    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "display_title" ]
    }
    get table_contents_url, params: { per_page: 20 }

    assert_response :success
    assert_select "th", text: "Display Title"
    assert_includes @response.body, @matching_content.display_title
  end

  test "advanced filters persist after per page update" do
    get table_contents_url, params: {
      filters: {
        "description" => { "value" => "hydrology" }
      }
    }
    get table_contents_url, params: { per_page: 20 }

    assert_response :success
    assert_includes @response.body, @matching_content.title
    refute_includes @response.body, @other_content.title
  end

  test "metadata filters persist in the table preference" do
    get table_contents_url, params: {
      filters: {
        "metadata_type:#{@metadata_type.id}" => { "metadatum_ids" => [ @history.id ] }
      }
    }
    get table_contents_url, params: { per_page: 20 }

    assert_response :success
    assert_includes @response.body, @matching_content.title
    refute_includes @response.body, @other_content.title

    get contents_url

    component_id = "contents-filter-metadata-type-#{@metadata_type.id}"
    assert_select "##{component_id}-metadatum-#{@history.id}-badge", text: @history.name
    assert_select "input##{component_id}-metadatum-#{@history.id}" \
      "[name='filters[metadata_type:#{@metadata_type.id}][metadatum_ids][]']" \
      "[value='#{@history.id}'][checked]"
    assert_equal(
      { "metadata_type:#{@metadata_type.id}" => { "metadatum_ids" => [ @history.id ] } },
      content_table_state.fetch("filters")
    )
  end

  test "legacy text metadata filters are removed while other saved state is preserved" do
    metadata_key = "metadata_type:#{@metadata_type.id}"
    ContentTablePreference.create!(
      user: @user,
      table_key: CONTENTS_TABLE_KEY,
      state: {
        "q" => "River",
        "filters" => {
          metadata_key => { "value" => "History" },
          "description" => { "value" => "Hydrology" }
        },
        "columns_present" => true,
        "columns" => [ "title", metadata_key ],
        "per_page" => 20,
        "sort_column" => "title",
        "sort_direction" => "asc",
        "page" => 1
      }
    )

    get contents_url

    assert_response :success
    state = content_table_state
    refute state.fetch("filters").key?(metadata_key)
    assert_equal({ "value" => "Hydrology" }, state.dig("filters", "description"))
    assert_equal "River", state.fetch("q")
    assert_equal 20, state.fetch("per_page")
    assert_equal [ "title", metadata_key ], state.fetch("columns")
    assert_equal [ "title", "asc" ], state.values_at("sort_column", "sort_direction")
  end

  test "clear filters preserves search per page and columns" do
    11.times do |index|
      create_content!(
        title: "River Extra #{index}",
        display_title: "Extra #{index}",
        description: "Hydrology field notes"
      )
    end
    cleared_filter_content = create_content!(
      title: "River Without Filter",
      display_title: "Cleared Filter Match",
      description: "Different field notes"
    )

    get table_contents_url, params: { per_page: 20 }
    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "display_title" ]
    }
    get table_contents_url, params: {
      q: "River",
      filters: {
        "description" => { "value" => "Hydrology" }
      }
    }
    get table_contents_url, params: { clear_filters: "1" }

    assert_response :success
    assert_select "th", text: "Display Title"
    assert_select "tbody tr", 13
    assert_includes @response.body, cleared_filter_content.display_title
    refute_includes @response.body, @other_content.display_title
  end

  test "index restores the saved table preference" do
    get table_contents_url, params: { per_page: 50 }
    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "display_title" ]
    }
    get table_contents_url, params: {
      q: "River",
      filters: {
        "description" => { "value" => "Hydrology" }
      }
    }
    get table_contents_url, params: {
      sort_column: "display_title",
      sort_state: "default"
    }
    get contents_url

    assert_response :success
    assert_select "select[name='per_page'] option[value='50'][selected]"
    assert_select "input[name='q'][value='River']"
    assert_select "input[name='filters[description][value]'][value='Hydrology']"
    assert_sort_header "Display Title", sort_key: "display_title", aria_sort: "ascending", current_direction: "asc"
    assert_includes @response.body, @matching_content.display_title
    refute_includes @response.body, @other_content.display_title

    assert_equal({
      "q" => "River",
      "filters" => { "description" => { "value" => "Hydrology" } },
      "columns" => [ "display_title" ],
      "per_page" => 50,
      "sort_column" => "display_title",
      "sort_direction" => "asc",
      "page" => 1
    }, content_table_state.slice("q", "filters", "columns", "per_page", "sort_column", "sort_direction", "page"))
  end

  test "table preferences survive authentication and remain isolated across browser sessions" do
    get table_contents_url, params: { q: "River", per_page: 50 }

    delete destroy_user_session_url
    post user_session_url, params: { user: { email: @user.email, password: "password" } }
    get contents_url

    assert_response :success
    assert_select "input[name='q'][value='River']"
    assert_select "select[name='per_page'] option[value='50'][selected]"

    same_user_browser = signed_in_browser(@user)
    same_user_browser.get contents_url
    same_user_page = Rails::Dom::Testing.html_document.parse(same_user_browser.response.body)

    assert_equal "River", same_user_page.at_css("input[name='q']")["value"]
    assert same_user_page.at_css("select[name='per_page'] option[value='50'][selected]")
    refute_includes same_user_browser.response.body, @other_content.title

    other_user = User.create!(
      name: "Other Table User",
      email: "other-table-user@example.com",
      password: "password",
      role: :volunteer
    )
    other_user_browser = signed_in_browser(other_user)
    other_user_browser.get contents_url
    other_user_page = Rails::Dom::Testing.html_document.parse(other_user_browser.response.body)

    assert_equal "", other_user_page.at_css("input[name='q']")["value"]
    assert other_user_page.at_css("select[name='per_page'] option[value='10'][selected]")
    assert_includes other_user_browser.response.body, @other_content.title
    assert_nil ContentTablePreference.find_by(user: other_user, table_key: CONTENTS_TABLE_KEY)
  end

  test "submitted table key cannot select another preference" do
    other_preference = ContentTablePreference.create!(
      user: @user,
      table_key: "shelves.123.contents",
      state: { "q" => "Mountain" }
    )

    get table_contents_url, params: {
      table_key: other_preference.table_key,
      q: "River"
    }

    assert_response :success
    assert_includes @response.body, @matching_content.title
    refute_includes @response.body, @other_content.title
    assert_equal "River", content_table_state.fetch("q")
    assert_equal({ "q" => "Mountain" }, other_preference.reload.state)
  end

  test "saved page is restored and clamped when records disappear" do
    create_paginated_contents!(18)

    get table_contents_url, params: { page: 2 }
    assert_equal 2, content_table_state.fetch("page")

    get contents_url

    assert_response :success
    assert_includes @response.body, @matching_content.title
    assert_equal 2, content_table_state.fetch("page")

    Content.where.not(id: @matching_content.id).destroy_all
    get contents_url

    assert_response :success
    assert_includes @response.body, @matching_content.title
    assert_equal 1, content_table_state.fetch("page")
  end

  test "query changes reset the saved page" do
    create_paginated_contents!(28, title_prefix: "River Extra", description: "Hydrology field notes")

    get table_contents_url, params: { page: 2 }
    assert_saved_page 2

    get table_contents_url, params: { q: "River" }
    assert_saved_page 1

    get table_contents_url, params: { page: 2 }
    get table_contents_url, params: { filters: { "description" => { "value" => "Hydrology" } } }
    assert_saved_page 1

    get table_contents_url, params: { page: 2 }
    get table_contents_url, params: { per_page: 20 }
    assert_saved_page 1

    get table_contents_url, params: { page: 2 }
    get table_contents_url, params: { sort_column: "title", sort_state: "default" }
    assert_saved_page 1
  end

  test "column changes retain page and clear sorting for a hidden column" do
    create_paginated_contents!(18)
    get table_contents_url, params: {
      columns_present: "1",
      columns: %w[title display_title]
    }
    get table_contents_url, params: { sort_column: "title", sort_state: "default" }
    get table_contents_url, params: { page: 2 }

    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "display_title" ]
    }

    assert_response :success
    assert_saved_page 2
    assert_nil content_table_state["sort_column"]
    assert_nil content_table_state["sort_direction"]
    assert_nil content_header("Title")
    assert_sort_header "Display Title", sort_key: "display_title", aria_sort: "none", current_direction: "default"
  end

  test "reset deletes only the contents table preference" do
    ContentTablePreference.create!(
      user: @user,
      table_key: CONTENTS_TABLE_KEY,
      state: { "q" => "River" }
    )
    other_preference = ContentTablePreference.create!(
      user: @user,
      table_key: "shelves.123.contents",
      state: { "q" => "Mountain" }
    )

    delete reset_table_contents_url, params: { table_key: other_preference.table_key }

    assert_response :see_other
    assert_redirected_to contents_url
    assert_nil ContentTablePreference.find_by(user: @user, table_key: CONTENTS_TABLE_KEY)
    assert_equal({ "q" => "Mountain" }, other_preference.reload.state)

    follow_redirect!
    assert_select "input[name='q'][value='']"
  end

  test "index deletes legacy session state without migrating it" do
    legacy_session = {
      "contents_index_state" => {
        "q" => "Mountain",
        "per_page" => 50
      }
    }

    get contents_url, env: {
      "action_dispatch.request.unsigned_session_cookie" => legacy_session
    }

    assert_response :success
    assert_nil request.session["contents_index_state"]
    assert_nil ContentTablePreference.find_by(user: @user, table_key: CONTENTS_TABLE_KEY)
    assert_select "input[name='q'][value='']"
  end

  test "pagination URLs contain only the page after table mutations" do
    create_paginated_contents!(18, title_prefix: "River Extra", description: "Hydrology field notes")

    get table_contents_url, params: {
      q: "River",
      filters: { "description" => { "value" => "Hydrology" } },
      sort_column: "title",
      sort_state: "default"
    }

    assert_response :success
    assert_select "turbo-frame#contents_table[data-turbo-prefetch='false']"
    pagination_links = css_select("nav.pagy-bootstrap a.page-link[href]")
    assert_predicate pagination_links, :any?
    pagination_links.each do |link|
      query = Rack::Utils.parse_nested_query(URI.parse(link["href"]).query.to_s)
      assert_equal [ "page" ], query.keys
    end
  end

  test "invalid state params are ignored" do
    11.times do |index|
      create_content!(
        title: "Extra #{index}",
        display_title: "Extra #{index}",
        description: "Other field notes"
      )
    end

    get table_contents_url, params: {
      per_page: 999,
      filters: {
        "not_a_column" => { "value" => "Nope" }
      }
    }

    assert_response :success
    assert_select "tbody tr", 10
    assert_select "th", text: "not_a_column", count: 0
  end

  test "invalid columns are ignored" do
    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "not_a_column" ]
    }

    assert_response :success
    assert_select "th", text: "not_a_column", count: 0
    assert_select "td", text: "No columns selected."
  end

  test "pagination links target table action" do
    11.times do |index|
      create_content!(
        title: "Extra #{index}",
        display_title: "Extra #{index}",
        description: "Other field notes"
      )
    end

    get contents_url

    assert_response :success
    assert_select "turbo-frame#contents_table nav.pagy-bootstrap.series-nav ul.pagination" do
      assert_select "li.page-item a.page-link[href='#{table_contents_path}?page=2']"
    end
  end

  test "every visible content and metadata header is a direct Turbo sort link" do
    language_type = MetadataType.create!(
      name: "Language",
      order: 2,
      user: @user
    )
    expected_headers = [
      [ "ID", "id" ],
      [ "Title", "title" ],
      [ "Display Title", "display_title" ],
      [ "Description", "description" ],
      [ "Year of Publication", "year_of_publication" ],
      [ "Additional Notes", "additional_notes" ],
      [ "Date Created", "created_at" ],
      [ "Date Updated", "updated_at" ],
      [ "Added by", "added_by" ],
      [ "Subject", "metadata_type:#{@metadata_type.id}" ],
      [ "Language", "metadata_type:#{language_type.id}" ]
    ]

    get table_contents_url, params: {
      columns_present: "1",
      columns: expected_headers.map(&:last)
    }

    assert_response :success
    assert_select "thead th", count: expected_headers.size + 2
    expected_headers.each do |label, sort_key|
      assert_sort_header label,
        sort_key: sort_key,
        aria_sort: "none",
        current_direction: "default"
    end
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0
  end

  test "sort header sends current state and server advances through all three states" do
    zulu_content = create_content!(
      title: "Zulu File",
      display_title: "Zulu Display",
      description: "Zulu notes"
    )
    @matching_content.update_column(:created_at, Time.zone.local(2026, 1, 3))
    zulu_content.update_column(:created_at, Time.zone.local(2026, 1, 2))
    @other_content.update_column(:created_at, Time.zone.local(2026, 1, 1))

    get contents_url

    assert_equal [ "River Archive", "Zulu File", "Mountain File" ], content_column_values("Title")
    assert_sort_header "Title", sort_key: "title", aria_sort: "none", current_direction: "default"

    click_content_header "Title"

    assert_equal [ "Mountain File", "River Archive", "Zulu File" ], content_column_values("Title")
    assert_sort_header "Title", sort_key: "title", aria_sort: "ascending", current_direction: "asc"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 1

    click_content_header "Title"

    assert_equal [ "Zulu File", "River Archive", "Mountain File" ], content_column_values("Title")
    assert_sort_header "Title", sort_key: "title", aria_sort: "descending", current_direction: "desc"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 1

    click_content_header "Title"

    assert_equal [ "River Archive", "Zulu File", "Mountain File" ], content_column_values("Title")
    assert_sort_header "Title", sort_key: "title", aria_sort: "none", current_direction: "default"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0
  end

  test "sorting another column replaces the active sort" do
    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "title", "display_title" ]
    }

    click_content_header "Title"

    assert_sort_header "Title", sort_key: "title", aria_sort: "ascending", current_direction: "asc"
    assert_sort_header "Display Title", sort_key: "display_title", aria_sort: "none", current_direction: "default"

    click_content_header "Display Title"

    assert_equal [ "Display Match", "Display Miss" ], content_column_values("Display Title")
    assert_sort_header "Title", sort_key: "title", aria_sort: "none", current_direction: "default"
    assert_sort_header "Display Title", sort_key: "display_title", aria_sort: "ascending", current_direction: "asc"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 1
  end

  test "all fixed database columns apply ascending descending and null-last ordering" do
    third_content = create_content!(
      title: "Third File",
      display_title: "Third Display",
      description: "Temporary notes"
    )
    first_time = Time.zone.local(2026, 1, 1)
    second_time = Time.zone.local(2026, 1, 2)
    third_time = Time.zone.local(2026, 1, 3)
    @matching_content.update_columns(
      description: "Bravo",
      year_of_publication: 2025,
      additional_notes: "Bravo notes",
      created_at: second_time,
      updated_at: second_time
    )
    @other_content.update_columns(
      description: nil,
      year_of_publication: nil,
      additional_notes: nil,
      created_at: first_time,
      updated_at: third_time
    )
    third_content.update_columns(
      description: "alpha",
      year_of_publication: 2024,
      additional_notes: "alpha notes",
      created_at: third_time,
      updated_at: first_time
    )

    cases = [
      [ "ID", "id",
        [ @matching_content.title, @other_content.title, third_content.title ],
        [ third_content.title, @other_content.title, @matching_content.title ] ],
      [ "Description", "description",
        [ third_content.title, @matching_content.title, @other_content.title ],
        [ @matching_content.title, third_content.title, @other_content.title ] ],
      [ "Year of Publication", "year_of_publication",
        [ third_content.title, @matching_content.title, @other_content.title ],
        [ @matching_content.title, third_content.title, @other_content.title ] ],
      [ "Additional Notes", "additional_notes",
        [ third_content.title, @matching_content.title, @other_content.title ],
        [ @matching_content.title, third_content.title, @other_content.title ] ],
      [ "Date Created", "created_at",
        [ @other_content.title, @matching_content.title, third_content.title ],
        [ third_content.title, @matching_content.title, @other_content.title ] ],
      [ "Date Updated", "updated_at",
        [ third_content.title, @matching_content.title, @other_content.title ],
        [ @other_content.title, @matching_content.title, third_content.title ] ]
    ]

    cases.each do |label, key, ascending_titles, descending_titles|
      get table_contents_url, params: {
        columns_present: "1",
        columns: [ "title", key ]
      }

      click_content_header label
      assert_equal ascending_titles, content_column_values("Title"), "#{label} ascending"

      click_content_header label
      assert_equal descending_titles, content_column_values("Title"), "#{label} descending"
    end
  end

  test "sort and search persist across direct header requests" do
    create_content!(
      title: "Zebra File",
      display_title: "Zebra Display",
      description: "Zebra notes"
    )

    get contents_url
    click_content_header "Title"
    get table_contents_url, params: { q: "File" }

    assert_equal [ "Mountain File", "Zebra File" ], content_column_values("Title")
    assert_sort_header "Title", sort_key: "title", aria_sort: "ascending", current_direction: "asc"

    click_content_header "Title"

    assert_equal [ "Zebra File", "Mountain File" ], content_column_values("Title")
    refute_includes @response.body, @matching_content.title
    assert_sort_header "Title", sort_key: "title", aria_sort: "descending", current_direction: "desc"
  end

  test "sort persists across filters per page and pagination" do
    11.times do |index|
      create_content!(
        title: "Sorted Extra #{index.to_s.rjust(2, "0")}",
        display_title: "Extra #{index}",
        description: "Other notes"
      )
    end

    get contents_url
    click_content_header "Title"
    get table_contents_url, params: { per_page: 20 }
    get table_contents_url, params: {
      filters: { "description" => { "value" => "field notes" } }
    }

    assert_sort_header "Title", sort_key: "title", aria_sort: "ascending", current_direction: "asc"
    assert_equal [ "Mountain File", "River Archive" ], content_column_values("Title")

    get table_contents_url, params: { clear_filters: "1" }
    get table_contents_url, params: { per_page: 10 }
    get table_contents_url, params: { page: 2 }

    assert_sort_header "Title", sort_key: "title", aria_sort: "ascending", current_direction: "asc"
    assert_equal [ "Sorted Extra 08", "Sorted Extra 09", "Sorted Extra 10" ], content_column_values("Title")
  end

  test "stale malformed and partial sort requests preserve the active sort" do
    get contents_url
    click_content_header "Title"

    get table_contents_url, params: { sort_column: "title", sort_state: "default" }
    get table_contents_url, params: { sort_column: "title", sort_state: "sideways" }
    get table_contents_url, params: { sort_column: "title" }

    assert_sort_header "Title", sort_key: "title", aria_sort: "ascending", current_direction: "asc"
    assert_equal [ "Mountain File", "River Archive" ], content_column_values("Title")
  end

  test "hidden and invalid sort state is ignored and does not persist" do
    get contents_url
    click_content_header "Title"

    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "display_title" ]
    }

    assert_nil content_header("Title")
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0

    get table_contents_url, params: { sort_column: "title", sort_state: "default" }
    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "title", "display_title" ]
    }

    assert_sort_header "Title", sort_key: "title", aria_sort: "none", current_direction: "default"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0

    get table_contents_url, params: { sort_column: "not_a_column", sort_state: "default" }

    assert_sort_header "Title", sort_key: "title", aria_sort: "none", current_direction: "default"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0

    get table_contents_url, params: { sort_column: "title", sort_state: "sideways" }

    assert_sort_header "Title", sort_key: "title", aria_sort: "none", current_direction: "default"
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0
  end

  test "metadata sorting uses the lowest value per type and keeps missing values last" do
    language_type = MetadataType.create!(
      name: "Language",
      order: 2,
      user: @user
    )
    zoology = Metadatum.create!(
      name: "Zoology",
      metadata_type: @metadata_type,
      user: @user,
      under_review: false
    )
    arabic = Metadatum.create!(
      name: "Arabic",
      metadata_type: language_type,
      user: @user,
      under_review: false
    )
    english = Metadatum.create!(
      name: "English",
      metadata_type: language_type,
      user: @user,
      under_review: false
    )
    @matching_content.metadata << [ zoology, english ]
    @other_content.metadata << arabic
    untagged_content = create_content!(
      title: "Untagged File",
      display_title: "Untagged",
      description: "No metadata"
    )
    subject_key = "metadata_type:#{@metadata_type.id}"
    language_key = "metadata_type:#{language_type.id}"

    get table_contents_url, params: {
      columns_present: "1",
      columns: [ "title", subject_key, language_key ]
    }

    assert_sort_header "Subject", sort_key: subject_key, aria_sort: "none", current_direction: "default"
    assert_sort_header "Language", sort_key: language_key, aria_sort: "none", current_direction: "default"

    click_content_header "Subject"

    assert_equal [ @matching_content.title, @other_content.title, untagged_content.title ], content_column_values("Title")
    assert_equal "History, Zoology", content_column_values("Subject").first
    assert_includes @response.body, zoology.name
    assert_sort_header "Subject", sort_key: subject_key, aria_sort: "ascending", current_direction: "asc"

    click_content_header "Subject"

    assert_equal [ @other_content.title, @matching_content.title, untagged_content.title ], content_column_values("Title")
    assert_sort_header "Subject", sort_key: subject_key, aria_sort: "descending", current_direction: "desc"

    click_content_header "Language"

    assert_equal [ @other_content.title, @matching_content.title, untagged_content.title ], content_column_values("Title")
    assert_sort_header "Subject", sort_key: subject_key, aria_sort: "none", current_direction: "default"
    assert_sort_header "Language", sort_key: language_key, aria_sort: "ascending", current_direction: "asc"
    assert_select "tbody tr", count: 3
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 1

    get table_contents_url, params: {
      filters: { language_key => { "metadatum_ids" => [ english.id ] } }
    }

    assert_equal [ @matching_content.title ], content_column_values("Title")

    language_type.destroy!
    get table_contents_url

    assert_response :success
    assert_nil content_header("Language")
    assert_select "th[aria-sort='ascending'], th[aria-sort='descending']", count: 0
    refute_includes content_table_state.fetch("columns"), language_key
    refute content_table_state.fetch("filters").key?(language_key)
    assert_nil content_table_state["sort_column"]
    assert_nil content_table_state["sort_direction"]
  end

  test "added by sorts by the displayed user value" do
    alpha_user = User.create!(
      name: "Alpha Author",
      email: "alpha-author@example.com",
      password: "password",
      role: :volunteer
    )
    create_content!(
      title: "Alpha Author File",
      display_title: "Alpha Author Display",
      description: "Authored elsewhere",
      user: alpha_user
    )
    fallback_user = User.create!(
      name: "Temporary Author",
      email: "aardvark-author@example.com",
      password: "password",
      role: :volunteer
    )
    fallback_user.update_column(:name, "\t")
    create_content!(
      title: "Fallback Author File",
      display_title: "Fallback Author Display",
      description: "Authored with an email fallback",
      user: fallback_user
    )

    get contents_url
    click_content_header "Added by"

    assert_equal fallback_user.email, content_column_values("Added by").first
    assert_sort_header "Added by", sort_key: "added_by", aria_sort: "ascending", current_direction: "asc"

    click_content_header "Added by"

    assert_equal fallback_user.email, content_column_values("Added by").last
    assert_sort_header "Added by", sort_key: "added_by", aria_sort: "descending", current_direction: "desc"
  end

  test "intern plus can open the trash confirmation and trash with a comment" do
    @user.update!(role: :intern_plus)

    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_select "a.btn-outline-danger[href='#{trash_confirmation_content_path(@matching_content)}']",
      text: "Trash"

    get trash_confirmation_content_url(@matching_content, navigation: "token"), headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_select "turbo-frame#modal .modal-title", text: /Move #{@matching_content.display_title} to Trash/
    assert_select "form[action='#{trash_content_path(@matching_content)}']" do
      assert_select "textarea[name='content[trash_comment]']"
      assert_select "input[type='submit'][value='Move to Trash']"
    end
    assert_select "a[href='#{content_path(@matching_content, navigation: "token")}']", text: "Cancel"

    patch trash_content_url(@matching_content),
      params: { content: { trash_comment: "  Duplicate scan  " } },
      headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_select "turbo-stream[action='refresh']"
    assert @matching_content.reload.trashed?
    assert_equal "Duplicate scan", @matching_content.trash_comment
  end

  test "users below intern plus cannot see or use trash actions" do
    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS

    assert_response :success
    assert_select "a", text: "Trash", count: 0

    get trash_confirmation_content_url(@matching_content), headers: TURBO_FRAME_HEADERS
    assert_redirected_to root_url

    sign_in @user
    patch trash_content_url(@matching_content), params: { content: { trash_comment: "No" } }
    assert_redirected_to root_url
    refute @matching_content.reload.trashed?
  end

  test "trashed content is hidden from normal listings and previews" do
    @matching_content.trash!(comment: "Hidden")

    get contents_url

    assert_response :success
    refute_includes response.body, @matching_content.title
    assert_includes response.body, @other_content.title

    get content_url(@matching_content), headers: TURBO_FRAME_HEADERS
    assert_response :not_found
  end

  test "only admins can list restore and permanently delete trashed content" do
    @matching_content.trash!(comment: "Administrative review")

    get trash_contents_url
    assert_redirected_to root_url

    sign_in @user
    patch restore_content_url(@matching_content)
    assert_redirected_to root_url
    assert @matching_content.reload.trashed?

    sign_in @user
    delete content_url(@matching_content)
    assert_redirected_to root_url
    assert Content.exists?(@matching_content.id)

    @user.update!(role: :admin)
    sign_in @user
    get trash_contents_url

    assert_response :success
    assert_select "h1", text: "Trash"
    assert_select "a.dropdown-item[href='#{trash_contents_path}']", text: "Trash"
    assert_select "##{ActionView::RecordIdentifier.dom_id(@matching_content, :trash)}" do
      assert_select "td", text: "Administrative review"
      assert_select "form[action='#{restore_content_path(@matching_content)}']", text: /Restore/
      assert_select "form[action='#{content_path(@matching_content)}']", text: /Delete Permanently/
    end

    patch restore_content_url(@matching_content)

    assert_redirected_to trash_contents_path
    refute @matching_content.reload.trashed?
    assert_nil @matching_content.trash_comment

    @matching_content.trash!(comment: "Delete")
    assert_difference("Content.count", -1) do
      delete content_url(@matching_content)
    end
    assert_redirected_to trash_contents_path
  end

  private

  def content_header(label)
    css_select("thead th").find { |header| header.text.squish.start_with?(label) }
  end

  def content_sort_link(label)
    header = content_header(label)
    assert header, "Expected a visible #{label.inspect} content table header"

    link = header.at_css("a")
    assert link, "Expected #{label.inspect} header to contain a sort link"
    link
  end

  def sort_link_params(label)
    uri = URI.parse(content_sort_link(label)["href"])
    Rack::Utils.parse_nested_query(uri.query.to_s)
  end

  def assert_sort_header(label, sort_key:, aria_sort:, current_direction:)
    header = content_header(label)
    assert header, "Expected a visible #{label.inspect} content table header"
    assert_equal aria_sort, header["aria-sort"]

    link = content_sort_link(label)
    uri = URI.parse(link["href"])
    assert_equal table_contents_path, uri.path
    assert_equal "contents_table", link["data-turbo-frame"]
    assert_equal "false", link["data-turbo-prefetch"]
    assert_equal sort_key, sort_link_params(label)["sort_column"]
    assert_equal current_direction, sort_link_params(label)["sort_state"]
  end

  def click_content_header(label)
    get content_sort_link(label)["href"], headers: { "Turbo-Frame" => "contents_table" }

    assert_response :success
    assert_select "turbo-frame#contents_table", count: 1
  end

  def content_column_values(label)
    headers = css_select("thead th")
    column_index = headers.index { |header| header.text.squish.start_with?(label) }
    assert_not_nil column_index, "Expected a visible #{label.inspect} content table column"

    css_select("tbody tr").map do |row|
      row.css("td")[column_index].text.squish
    end
  end

  def content_table_state
    ContentTablePreference.find_by!(user: @user, table_key: CONTENTS_TABLE_KEY).state
  end

  def assert_saved_page(page)
    assert_equal page, content_table_state.fetch("page")
  end

  def create_paginated_contents!(count, title_prefix: "Page Extra", description: "Other field notes")
    count.times do |index|
      create_content!(
        title: "#{title_prefix} #{index}",
        display_title: "Page display #{index}",
        description:
      )
    end
  end

  def signed_in_browser(user)
    ActionDispatch::Integration::Session.new(Rails.application).tap do |browser|
      browser.post user_session_path, params: {
        user: { email: user.email, password: "password" }
      }
    end
  end

  def create_content!(
    title:,
    display_title:,
    description:,
    user: @user,
    filename: "#{title.parameterize}.pdf",
    content_type: "application/pdf",
    bytes: "file contents for #{title}"
  )
    content = user.contents.build(
      title: title,
      display_title: display_title,
      description: description,
      year_of_publication: 2026,
      additional_notes: "Additional content details"
    )
    content.file.attach(
      io: StringIO.new(bytes),
      filename:,
      content_type:
    )
    content.save!
    content
  end
end
