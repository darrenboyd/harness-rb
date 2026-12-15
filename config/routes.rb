Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  resource :session, only: %i[new create destroy]

  root "work_items#index"
  resources :runs, only: :show
  resources :jobs, only: %i[create show]
  resources :budgets, only: :index
  resources :work_items, only: [] do
    post :retry, on: :member
  end
end
