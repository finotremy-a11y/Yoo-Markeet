class PrivateDiscoveryCleanup
  def self.call(user:)
    ActsAsTenant.without_tenant do
      Cart.where(user_id: user.id).delete_all
      ProductFavorite.where(user_id: user.id).delete_all
      ShopFollow.where(user_id: user.id).delete_all
      ProductReport.where(reporter_id: user.id).update_all(reporter_id: nil)
    end
  end
end
