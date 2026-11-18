class NotificationPreferencesController < ApplicationController
  def show
    authorize Current.user, :show?
    load_preferences
  end

  def update
    authorize Current.user, :update?
    value = params.require(:notification_preference).permit(:category, :channel, :enabled)
    raise NotificationPreferences::InvalidPreference unless %w[0 1].include?(value[:enabled])

    NotificationPreferences.update!(actor: Current.user, category: value[:category],
      channel: value[:channel], enabled: value[:enabled] == "1")
    redirect_to notification_preferences_path, notice: t("notification_preferences.updated")
  rescue NotificationPreferences::InvalidPreference, ActionController::ParameterMissing
    load_preferences
    flash.now[:alert] = t("notification_preferences.invalid")
    render :show, status: :unprocessable_entity
  end

  private
    def load_preferences
      @preferences = NotificationPreference::CHANNELS_BY_CATEGORY.flat_map do |category, channels|
        channels.map do |channel|
          { category:, channel:, enabled: NotificationPreferences.enabled?(user: Current.user, category:, channel:) }
        end
      end
    end
end
