Rails.application.routes.draw do
  constraints subdomain: 'admin' do
    ActiveAdmin.routes(self)
    get "/login", to: "sessions#new" # , constraints: { subdomain: :admin }
    post "/login", to: "sessions#create" # , constraints: { subdomain: :admin }

    post "/passkeys/create_options", to: "passkeys#create_options"
    post "/passkeys/create", to: "passkeys#create"
    delete "/passkeys/:id", to: "passkeys#destroy", as: :passkey

    get "/read", to: "read#index", as: :read
    get "/read/service_worker", to: "read#service_worker", as: :read_service_worker
    get "/read/manifest", to: "read#manifest", as: :read_manifest
    get "/read/articles", to: "read#articles", as: :read_articles
    get "/read/articles/:id/content", to: "read#content", as: :read_article_content
    post "/read/articles/:id/archive", to: "read#archive", as: :read_article_archive
    delete "/read/articles/:id/archive", to: "read#unarchive"
  end

  post "/passkeys/authenticate_options", to: "passkeys#authenticate_options"
  post "/passkeys/authenticate", to: "passkeys#authenticate"

  get "podcasts/:id", to: "libraries#podcast", as: :podcasts
  resources :media_items, only: [] do
    get '/video', action: "video"
    get '/audio', action: "audio"
  end
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Defines the root path route ("/")
  # root "posts#index"
end
