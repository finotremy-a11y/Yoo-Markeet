class RemoveGroupPrimaryTrigger < ActiveRecord::Migration[8.1]
  def up
    execute "DROP TRIGGER IF EXISTS group_memberships_require_primary ON group_memberships"
    execute "DROP TRIGGER IF EXISTS groups_require_primary ON groups"
    execute "DROP FUNCTION IF EXISTS enforce_active_group_primary()"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
