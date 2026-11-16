class RenameGroupEventChanges < ActiveRecord::Migration[8.1]
  def change
    rename_column :group_events, :changes, :event_data
  end
end
