class ExpandPlatformCommunicationAudiences < ActiveRecord::Migration[8.1]
  def change
    add_reference :communications, :target_shop, foreign_key: { to_table: :shops }

    remove_check_constraint :communications, name: "communications_target_kind_check"
    add_check_constraint :communications,
      "(scope_kind = 'shop' AND target_kind IN ('groups', 'shop_followers')) OR " \
      "(scope_kind = 'platform' AND target_kind IN ('platform_users', 'platform_shop_responsibles', " \
      "'platform_sellers', 'platform_customers', 'platform_shop_accounts', 'platform_all_users'))",
      name: "communications_target_kind_check"

    remove_check_constraint :communications, name: "communications_target_category_check"
    add_check_constraint :communications,
      "(target_kind = 'groups' AND category IN ('group_announcements', 'promotions')) OR " \
      "(target_kind = 'shop_followers' AND category IN ('shop_news', 'promotions')) OR " \
      "(target_kind IN ('platform_users', 'platform_shop_responsibles', 'platform_sellers', " \
      "'platform_customers', 'platform_shop_accounts', 'platform_all_users') AND " \
      "category IN ('shop_news', 'promotions'))",
      name: "communications_target_category_check"

    add_check_constraint :communications,
      "(target_kind = 'platform_shop_accounts') = (target_shop_id IS NOT NULL)",
      name: "communications_target_shop_check"
  end
end
