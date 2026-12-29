module ConversationIndexContext
  private
    def with_locked_conversation_index
      return yield unless Current.user.active?

      Conversation.transaction do
        ConversationWorkflow.lock_actor!(Current.user)
        access = ShopAccess.resolve(user: Current.user)
        Shop.lock.find(access.shop.id) if access&.staff?
        yield
      end
    end
end
