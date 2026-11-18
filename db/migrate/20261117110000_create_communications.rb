class CreateCommunications < ActiveRecord::Migration[8.1]
  def change
    create_table :communications do |t|
      t.string :scope_kind, null: false
      t.references :shop, foreign_key: true
      t.references :author, null: false, foreign_key: { to_table: :users }
      t.references :weekly_offer, foreign_key: true
      t.string :category, null: false
      t.string :subject, null: false
      t.text :body, null: false
      t.string :status, null: false, default: "draft"
      t.integer :revision, null: false, default: 1
      t.string :target_kind, null: false
      t.string :idempotency_key, null: false
      t.datetime :confirmed_at
      t.integer :confirmed_revision
      t.string :confirmed_recipients_digest, limit: 64
      t.timestamps
    end
    add_index :communications, [ :author_id, :idempotency_key ], unique: true,
      name: "index_communications_on_author_and_idempotency_key"
    add_index :communications, [ :author_id, :status, :created_at, :id ]
    add_index :communications, [ :shop_id, :created_at, :id ]
    add_index :communications, [ :id, :shop_id ], unique: true
    add_check_constraint :communications,
      "((scope_kind = 'shop' AND shop_id IS NOT NULL) OR (scope_kind = 'platform' AND shop_id IS NULL))",
      name: "communications_scope_check"
    add_check_constraint :communications,
      "category IN ('group_announcements', 'shop_news', 'promotions')",
      name: "communications_category_check"
    add_check_constraint :communications,
      "((scope_kind = 'shop' AND target_kind IN ('groups', 'shop_followers')) OR " \
      "(scope_kind = 'platform' AND target_kind = 'platform_users'))",
      name: "communications_target_kind_check"
    add_check_constraint :communications,
      "((target_kind = 'groups' AND category IN ('group_announcements', 'promotions')) OR " \
      "(target_kind = 'shop_followers' AND category IN ('shop_news', 'promotions')) OR " \
      "(target_kind = 'platform_users' AND category IN ('shop_news', 'promotions')))",
      name: "communications_target_category_check"
    add_check_constraint :communications,
      "status IN ('draft', 'confirmed') AND revision > 0 AND " \
      "length(subject) BETWEEN 1 AND 200 AND length(body) BETWEEN 1 AND 10000 AND " \
      "length(idempotency_key) BETWEEN 1 AND 128 AND " \
      "((status = 'draft' AND confirmed_at IS NULL AND confirmed_revision IS NULL AND confirmed_recipients_digest IS NULL) OR " \
      "(status = 'confirmed' AND confirmed_at IS NOT NULL AND confirmed_revision = revision AND confirmed_recipients_digest ~ '^[0-9a-f]{64}$'))",
      name: "communications_content_status_check"
    add_foreign_key :communications, :weekly_offers,
      column: [ :weekly_offer_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :communication_targets do |t|
      t.references :communication, null: false, foreign_key: true
      t.references :group, foreign_key: true
      t.references :user, foreign_key: true
      t.bigint :shop_id
      t.timestamps
    end
    add_index :communication_targets, :shop_id
    add_index :communication_targets, [ :communication_id, :group_id ], unique: true,
      where: "group_id IS NOT NULL", name: "index_communication_targets_on_communication_and_group"
    add_index :communication_targets, [ :communication_id, :user_id ], unique: true,
      where: "user_id IS NOT NULL", name: "index_communication_targets_on_communication_and_user"
    add_check_constraint :communication_targets,
      "(group_id IS NOT NULL AND user_id IS NULL AND shop_id IS NOT NULL) OR " \
      "(group_id IS NULL AND user_id IS NOT NULL AND shop_id IS NULL)",
      name: "communication_targets_one_target_check"
    add_foreign_key :communication_targets, :communications,
      column: [ :communication_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :communication_targets, :groups,
      column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :communication_recipients do |t|
      t.references :communication, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.bigint :shop_id
      t.string :channel, null: false
      t.string :status, null: false, default: "pending"
      t.string :suppression_reason, limit: 80
      t.integer :confirmed_revision, null: false
      t.integer :attempts, null: false, default: 0
      t.string :last_error_code, limit: 120
      t.datetime :delivered_at
      t.timestamps
    end
    add_index :communication_recipients, :shop_id
    add_index :communication_recipients, [ :id, :shop_id ], unique: true
    add_index :communication_recipients, [ :communication_id, :user_id, :channel ], unique: true,
      name: "index_communication_recipients_on_communication_user_channel"
    add_index :communication_recipients, [ :status, :id ], name: "index_communication_recipients_for_dispatch"
    add_index :communication_recipients, [ :user_id, :created_at, :id ]
    add_check_constraint :communication_recipients,
      "channel IN ('app', 'email') AND status IN ('pending', 'sent', 'failed', 'suppressed', 'unknown') AND " \
      "confirmed_revision > 0 AND attempts >= 0 AND " \
      "((status = 'sent') = (delivered_at IS NOT NULL)) AND " \
      "((status = 'suppressed') = (suppression_reason IS NOT NULL))",
      name: "communication_recipients_delivery_check"
    add_foreign_key :communication_recipients, :communications,
      column: [ :communication_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :communication_recipient_groups do |t|
      t.references :communication_recipient, null: false, foreign_key: true
      t.references :group, null: false, foreign_key: true
      t.bigint :shop_id, null: false
      t.datetime :membership_joined_at, null: false
      t.timestamps
    end
    add_index :communication_recipient_groups, :shop_id
    add_index :communication_recipient_groups, [ :communication_recipient_id, :group_id ],
      unique: true, name: "index_communication_recipient_groups_on_recipient_and_group"
    add_foreign_key :communication_recipient_groups, :communication_recipients,
      column: [ :communication_recipient_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :communication_recipient_groups, :groups,
      column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]

    add_reference :messages, :weekly_offer, foreign_key: true
    add_index :messages, [ :conversation_id, :weekly_offer_id ], unique: true,
      where: "weekly_offer_id IS NOT NULL", name: "index_messages_on_conversation_and_weekly_offer"
  end
end
