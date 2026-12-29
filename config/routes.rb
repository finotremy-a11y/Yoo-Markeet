Rails.application.routes.draw do
  if Rails.env.test?
    post "/twilio/sms/status", to: "twilio_sms_callbacks#create", as: :twilio_sms_status_callback
    post "/billing/resend/events", to: "billing_resend_events#create", as: :billing_resend_events
  end
  resource :session
  resource :registration, only: %i[new create]
  resource :account, only: %i[show update destroy]
  resource :buyer_dashboard, only: :show
  resource :shop_selection, only: %i[show update]
  resources :conversations, only: %i[index new create show] do
    post :access, on: :collection
    get :refresh, on: :member
    resource :read_receipt, only: :create, controller: :conversation_read_receipts
    resource :admin_support_realtime_grant, only: :create, controller: :admin_support_realtime_grants
    resources :messages, only: :create
    resource :closure, only: :create, controller: :conversation_closures
  end
  resources :messages, only: :update
  resources :message_reports, only: :create
  resources :moderation_reviews, only: %i[index show create]
  resources :message_attachments, only: :show
  resource :notification_preferences, only: %i[show update]
  resource :phone_contact, only: %i[show update]
  resources :personal_notifications, only: %i[index update]
  resources :communications, only: %i[index new create show edit update] do
    member do
      get :preview
      post :confirm
    end
  end
  resources :order_notifications, only: :index
  resources :delivery_notes, only: :show
  resources :groups, only: %i[index new create show update] do
    resource :dashboard, path: "admin", controller: :group_dashboards, only: :show
    resources :weekly_offers, only: %i[index show]
    resources :group_deliveries, only: :index
    resources :invitations, only: %i[create destroy], controller: :group_invitations
    resources :memberships, only: :destroy, controller: :group_memberships do
      post :leave, on: :collection
      post :suspend, on: :member
    end
  end
  resources :group_requests, only: %i[index new create]
  get "group-invitations", to: "group_invitations#show", as: :show_group_invitation
  post "group-invitations/accept", to: "group_invitations#accept", as: :accept_group_invitation
  get "staff-invitations", to: "shop_staff_invitations#show", as: :show_shop_staff_invitation
  post "staff-invitations/accept", to: "shop_staff_invitations#accept", as: :accept_shop_staff_invitation
  resources :invoice_drafts, only: %i[index show] do
    resources :versions, only: :show, controller: :invoice_draft_versions
  end
  resources :billing_credits, only: :show
  resources :orders, only: %i[index show create] do
    if Rails.env.test?
      resource :b2c_confirmation, only: :show, controller: :billing_b2c_order_confirmations
      get :b2c_invoice, to: "billing_b2c_customer_documents#invoice"
      get "b2c_credits/:id", to: "billing_b2c_customer_documents#credit", as: :b2c_credit
    end
    resources :group_delivery_responses, only: :create
    resource :cancellation_request, only: :create, controller: :order_cancellation_requests
    resources :price_proposals, only: [] do
      resource :decision, only: :create, controller: :order_price_proposal_decisions
    end
    resources :fulfillment_proposals, only: [] do
      resource :decision, only: :create, controller: :order_fulfillment_proposal_decisions
    end
  end
  resources :carts, only: %i[index show] do
    resource :group_context, only: %i[edit update], controller: :group_cart_contexts
    resources :cart_items, only: %i[update destroy]
    resource :checkout, only: %i[new create]
    resource :professional_context, only: %i[edit update], controller: :professional_cart_contexts
  end
  resources :group_deliveries, only: %i[new create show] do
    resources :proposals, only: %i[create destroy], controller: :group_delivery_proposals
  end
  resource :shop, only: %i[show create edit update] do
    post :close
  end
  resources :shop_media, only: :show, path: "media"
  resources :product_review_attachments, only: :show
  resources :passwords, param: :token
  resource :account_assistance_request, only: %i[new create]

  post "account/resend_verification", to: "email_verifications#create", as: :resend_email_verification
  get "email_verifications/:token", to: "email_verifications#show", as: :email_verification
  patch "email_verifications/:token", to: "email_verifications#update", as: :confirm_email_verification
  resources :email_changes, param: :token, only: %i[create show update]
  post "secondary_email", to: "secondary_emails#create", as: :secondary_email
  delete "secondary_email", to: "secondary_emails#destroy"
  get "secondary_emails/:token", to: "secondary_emails#show", as: :secondary_email_confirmation
  patch "secondary_emails/:token", to: "secondary_emails#update", as: :confirm_secondary_email
  resources :passkeys, only: %i[create destroy] do
    collection do
      post :options
    end
  end
  resource :mfa_recovery_codes, only: :create
  resource :platform_mfa_session, only: %i[new create], controller: :platform_mfa_sessions
  get "platform_mfa_session/options", to: "platform_mfa_sessions#options", as: :platform_mfa_options

  resource :seller_application, only: %i[new create show edit update] do
    post :submit, on: :collection
  end
  resources :seller_application_documents, only: %i[create show destroy] do
    post :replace, on: :member
  end

  namespace :admin do
    get "/", to: "dashboards#show", as: :dashboard
    resources :accounts, only: :index do
      post :access, on: :collection
    end
    resources :orders, only: %i[index show] do
      post :access, on: :collection
    end
    resources :fulfillment_points, only: %i[index show] do
      post :access, on: :collection
    end
    resources :shops, only: :index do
      post :access, on: :collection
    end
    resources :account_assistance_requests, only: :index do
      post :access, on: :collection
    end
    resources :product_categories, only: %i[index create update] do
      resource :archival, only: :create, controller: :product_category_archivals
    end
    resources :product_category_events, only: :index do
      post :access, on: :collection
    end
    resources :communication_deliveries, only: :index do
      collection { post :access }
      post :reconcile, on: :member
    end
    resources :communication_moderation_events, only: %i[index show create update] do
      post :access, on: :collection
    end
    resources :message_reports, only: %i[index show update]
    resources :product_reports, only: %i[index show] do
      post :access_queue, on: :collection
      post :close, on: :member
    end
    resources :moderation_reviews, only: %i[index show] do
      post :access_queue, on: :collection
      member do
        post :acknowledge
        post :request_information
        post :prioritize
        post :extend_deadline
        post :decide
        post :supersede
      end
    end
    resources :products, only: %i[index show] do
      post :access_queue, on: :collection
      post :moderate, on: :member
    end
    resources :seller_applications, only: %i[index show] do
      collection do
        post :access_queue
      end
      member do
        post :access
        post :request_information
        post :accept
        post :reject
      end
    end
    resources :seller_application_classifications, only: %i[index create update]
    resources :seller_document_requirements, only: %i[index create update]
  end
  namespace :seller do
    if Rails.env.test?
      resources :billing_incidents, only: [] do
        resource :delivery_reconciliation, only: %i[new create], controller: :billing_delivery_reconciliations
        resource :retry_simulation, only: %i[new create], controller: :billing_retry_simulations
        resource :eligibility_review_cycle, only: :create, controller: :billing_eligibility_review_cycles
        resources :eligibility_reviews, only: %i[new create], controller: :billing_eligibility_reviews do
          resource :decision, only: %i[new create], controller: :billing_eligibility_decisions
        end
      end
    end
    resources :staff_members, only: %i[index edit update destroy]
    resources :staff_invitations, only: %i[create destroy]
    resources :staff_events, only: :index
    resources :communication_delivery_pauses, only: %i[index update]
    resources :weekly_offers, only: %i[index show new create edit update] do
      resource :conversation_share, only: :new, controller: :weekly_offer_conversation_shares do
        post :preview
        post :confirm
      end
      resource :preview, only: :show, controller: :weekly_offer_previews
      resource :publication, only: :create, controller: :weekly_offer_publications
      resource :closure, only: :create, controller: :weekly_offer_closures
    end
    resources :group_requests, only: %i[index] do
      post :accept, on: :member
      post :refuse, on: :member
    end
    resources :professional_customers, only: %i[index new create show edit update] do
      resources :professional_contacts, only: %i[create update]
      resources :professional_addresses, only: %i[create update]
      resources :professional_customer_accesses, only: %i[create update]
      resources :invoice_drafts, only: %i[new create]
    end
    resources :invoice_drafts, only: [] do
      resources :versions, only: :create, controller: :invoice_draft_versions
      resources :billing_invoices, only: :create
      resource :billing_preview, only: %i[new create], controller: :billing_invoice_previews if Rails.env.test?
      if Rails.env.test?
        resource :billing_review, only: [], controller: :billing_invoice_reviews do
          post :prepare
          post :review
          post :confirm
        end
      end
      resource :abandonment, only: :create, controller: :invoice_draft_abandonments
    end
    resources :billing_invoices, only: :show do
      resources :credits, only: :create, controller: :billing_credits
    end
    resources :b2c_followups, only: :index, controller: :billing_b2c_followups if Rails.env.test?
    resources :orders, only: %i[index show] do
      if Rails.env.test?
        resource :b2c_confirmation, only: :show, controller: :billing_b2c_order_confirmations
        resource :b2c_handover, only: %i[create update destroy], controller: :billing_b2c_handovers
        resource :b2c_followup, only: :create, controller: :billing_b2c_followups
        resource :b2c_invoice, only: %i[create show], controller: :billing_b2c_invoices
        resource :b2c_credit, only: %i[create show], controller: :billing_b2c_credits
        resources :b2c_credits, only: :show, controller: :billing_b2c_credits
      end
      resources :events, only: :create, controller: :order_events
    end
    resources :order_exports, only: %i[new create show]
    resource :billing_synthetic_export, only: :create if Rails.env.test?
    resources :export_requests, only: :show
    resource :indicator_export, only: :create
    resources :professional_customer_exports, only: %i[new create show]
    resources :fulfillment_points, only: %i[index new create show edit update] do
      resources :fulfillment_slots, only: %i[create edit update]
    end
    resources :shop_media, only: %i[create show destroy], path: "media"
    resources :posts, only: %i[index create]
    resource :product_import, only: :create, controller: :product_imports
    resource :product_import_preview, only: :create, controller: :product_import_previews
    resource :product_import_preview_page, only: :create, controller: :product_import_preview_pages
    resource :product_import_confirmation, only: :create, controller: :product_import_confirmations
    resources :product_inventories, only: :index, path: "stock"
    resources :moderation_reviews, only: %i[index show] do
      post :provide_information, on: :member
      resources :review_attachments, only: :create
    end
    resources :products, only: %i[index new create edit update] do
      resource :code_correction, only: %i[new create], controller: :product_code_corrections
      resource :code_correction_preview, only: :create, controller: :product_code_correction_previews
      resource :moderation_review, only: :create, controller: :moderation_reviews
      resources :stock_movements, only: :create, controller: :stock_movements
      resource :inventory, only: %i[show update], controller: :product_inventories
      member do
        post :publish
        post :unpublish
      end
    end
  end
  get "/seller", to: "seller/dashboards#show", as: :seller_dashboard
  namespace :catalog do
    resource :local_search, only: %i[new create]
    resources :categories, only: :index
    resources :favorites, only: :index
    resources :feed, only: :index
    resources :products, only: %i[index show] do
      resource :cart_item, only: :create, controller: "/cart_items"
      resource :favorite, only: %i[create destroy]
      resources :reports, only: :create, controller: :product_reports
    end
    resources :shops, only: %i[index show] do
      resource :follow, only: %i[create destroy]
      resources :posts, only: :index
    end
  end
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check
  get "internal/admin-support-schema-readiness" => "admin_support_schema_readiness#show"

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  root "home#index"
end
