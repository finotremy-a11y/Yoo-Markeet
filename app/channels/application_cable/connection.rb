module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user, :current_session_id

    def connect
      set_current_user || reject_unauthorized_connection
    end

    private
      def set_current_user
        session = Session.includes(:user).find_by(id: cookies.signed[:session_id])
        if session && Current.set(session: nil, shop_access: nil, shop_context_snapshot: nil) {
            session.resume!(track_activity: false)
          }
          self.current_user = session.user
          self.current_session_id = session.id
        end
      end
  end
end
