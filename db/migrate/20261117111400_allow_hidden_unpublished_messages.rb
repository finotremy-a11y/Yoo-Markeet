class AllowHiddenUnpublishedMessages < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :messages, name: "messages_publication_check"
    add_check_constraint :messages,
      "status = 'hidden' OR ((status = 'published') = (published_at IS NOT NULL))",
      name: "messages_publication_check"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Hidden drafts must retain their unpublished state"
  end
end
