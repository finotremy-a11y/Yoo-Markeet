class CreateConversations < ActiveRecord::Migration[8.1]
  def change
    create_table :conversations do |t|
      t.string :scope_kind, null: false
      t.references :shop, foreign_key: true
      t.references :group, foreign_key: true
      t.references :order, foreign_key: true
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.string :subject, null: false
      t.string :status, null: false, default: "open"
      t.integer :revision, null: false, default: 0
      t.datetime :closed_at
      t.timestamps
    end
    add_check_constraint :conversations,
      "(scope_kind IN ('direct', 'support') AND shop_id IS NULL AND group_id IS NULL AND order_id IS NULL) OR " \
      "(scope_kind = 'shop' AND shop_id IS NOT NULL AND group_id IS NULL) OR " \
      "(scope_kind = 'group' AND shop_id IS NOT NULL AND group_id IS NOT NULL AND order_id IS NULL)",
      name: "conversations_scope_check"
    add_check_constraint :conversations, "status IN ('open', 'closed') AND ((status = 'closed') = (closed_at IS NOT NULL))",
      name: "conversations_status_check"
    add_check_constraint :conversations, "length(subject) BETWEEN 1 AND 200 AND revision >= 0", name: "conversations_subject_check"
    add_foreign_key :conversations, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :conversations, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_index :conversations, :group_id, unique: true, where: "group_id IS NOT NULL", name: "conversations_single_group_thread"
    add_index :conversations, [ :shop_id, :created_at, :id ]

    create_table :conversation_participants do |t|
      t.references :conversation, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.datetime :joined_at, null: false
      t.timestamps
    end
    add_index :conversation_participants, [ :conversation_id, :user_id ], unique: true

    create_table :messages do |t|
      t.references :conversation, null: false, foreign_key: true
      t.references :author, null: false, foreign_key: { to_table: :users }
      t.references :order, foreign_key: true
      t.text :body, null: false
      t.string :status, null: false, default: "published"
      t.string :idempotency_key, null: false
      t.datetime :published_at
      t.timestamps
    end
    add_index :messages, [ :conversation_id, :author_id, :idempotency_key ], unique: true, name: "messages_idempotency"
    add_index :messages, [ :conversation_id, :published_at, :id ]
    add_index :messages, [ :author_id, :created_at ]
    add_check_constraint :messages, "length(body) BETWEEN 1 AND 10000", name: "messages_body_check"
    add_check_constraint :messages,
      "status IN ('pending_scan','attachment_failed','awaiting_text_confirmation','published','hidden')",
      name: "messages_status_check"
    add_check_constraint :messages, "(status IN ('published','hidden')) = (published_at IS NOT NULL)", name: "messages_publication_check"
    add_check_constraint :messages, "length(idempotency_key) BETWEEN 1 AND 128", name: "messages_key_check"
  end
end
