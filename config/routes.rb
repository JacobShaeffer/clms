Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  namespace :admin do
    root to: "curators#stats"
    get "curators/stats", to: "curators#stats", as: :curator_stats
    get "curators/content", to: "curators#content", as: :curator_content
    get "logs", to: "logs#index"
    resources :users, except: %i[show destroy] do
      member { patch :toggle_active }
    end
  end
  resources :libraries, only: %i[ index show new create ] do
    resource :module_selection, controller: "library_module_selections", only: %i[ show update ], defaults: { format: :json }
    resource :banner, controller: "library_banners", only: %i[ edit update ]
    resources :library_folders, only: %i[ new create edit update ]
    resources :library_versions, only: %i[ new create ] do
      resource :build, controller: "library_builds", only: %i[ create show ], defaults: { format: :json } do
        get :download
      end
    end
    resources :changes, controller: "library_changes", only: %i[ index show ] do
      member do
        patch :undo
        patch :redo
      end
    end
    resource :edit_controls, controller: "library_edit_controls", only: [] do
      get :status
      patch :undo
      patch :redo
    end
    resource :folder_selection, controller: "library_folder_selections", only: [] do
      get :remove_confirmation
      delete :remove
      get :move
      patch :apply_move
      get :duplicate
      post :apply_duplicate
    end

    member do
      get :all_contents_table
      delete :reset_all_contents_table
      get :library_contents_table
      delete :reset_library_contents_table
      get :shelf_contents_table
      delete :reset_shelf_contents_table
      post :add_to_active_folder
    end
  end

  resources :library_assets do
    member do
      get :delete_confirmation
    end
  end
  resources :modules, controller: "modules" do
    member do
      get :delete_confirmation
    end
  end
  devise_for :users

  resources :contents, only: %i[ index show new create edit update destroy ] do
    collection do
      get :drafts
      post :save_draft
      delete "drafts/:draft_id", action: :destroy_draft, as: :destroy_draft
      get :trash, action: :trash_index
      post :validate_file
      get :table
      delete :reset_table
      post :add_to_shelves
      get :search
      post :add_new_metadatum
      get :add_existing_metadatum
    end

    member do
      get :issues
      get :library_locations
      get :trash_confirmation
      patch :trash
      patch :restore
      post :validate_file
    end
  end

  resources :shelves, only: %i[ index new create ] do
    member do
      get :table
      patch :activate
      patch :archive
      patch :move
      delete :reset_table
    end
  end

  resources :metadata_types do
    collection do
      get :edit_all
      patch :update_all
    end

    member do
      get :metadata_values
    end

    resources :metadata do
      member do
        patch :toggle_review
        get :tagged_items
        get :replace_confirmation
        patch :replace
        get :delete_confirmation
      end
    end
  end

  root "home#index"
end
