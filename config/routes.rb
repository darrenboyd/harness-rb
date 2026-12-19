Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  resource :session, only: %i[new create destroy]

  root "home#show"
  get "work" => "work_items#index", as: :work
  resource :detector, only: :show
  resource :dispatcher, only: :show
  resource :worker, only: :show
  resource :gate, only: :show
  resources :runs, only: :show
  resources :jobs, only: %i[create show]
  resources :budgets, only: :index
  resource :track_record, only: :show, path: "record" # the record's page
  resources :proposals, only: [] do
    resource :problem, only: %i[create destroy]
  end
  resources :work_items, only: :show, path: "work"
  resources :work_items, only: [] do
    post :retry, on: :member
  end
end
