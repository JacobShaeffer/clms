class ChangeContentAdditionalNotesToText < ActiveRecord::Migration[8.1]
  def up
    change_column :contents, :additional_notes, :text, using: "additional_notes::text"

    execute <<~SQL
      UPDATE content_table_preferences
      SET state = jsonb_set(state, '{filters,additional_notes,value}',
        to_jsonb(state #>> '{filters,additional_notes,value}'))
      WHERE jsonb_typeof(state #> '{filters,additional_notes,value}') = 'number'
    SQL
  end

  def down
    change_column :contents, :additional_notes, :integer, using: "additional_notes::integer"
  end
end
