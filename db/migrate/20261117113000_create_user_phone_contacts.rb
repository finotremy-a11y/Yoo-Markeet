class CreateUserPhoneContacts < ActiveRecord::Migration[8.1]
  def change
    create_table :user_phone_contacts do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      t.text :phone_number, null: false
      t.integer :revision, null: false, default: 1
      t.datetime :verified_at
      t.datetime :sms_consent_at
      t.integer :sms_consent_revision
      t.timestamps
    end
    add_check_constraint :user_phone_contacts, "revision > 0", name: "user_phone_contacts_revision_check"
    add_check_constraint :user_phone_contacts,
      "(sms_consent_at IS NULL AND sms_consent_revision IS NULL) OR " \
      "(sms_consent_at IS NOT NULL AND verified_at IS NOT NULL AND sms_consent_revision IS NOT NULL AND sms_consent_revision = revision)",
      name: "user_phone_contacts_consent_check"
  end
end
