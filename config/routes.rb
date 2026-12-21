Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  resource :session, only: %i[new create destroy]

  # The pages that read. Nothing that changes anything belongs in here, because each of them
  # also answers under /samples, where it reads the sample database (ApplicationController#in_world).
  reads = lambda do
    root "home#show"
    get "work" => "work_items#index", as: :work
    resource :detector, only: :show
    resource :dispatcher, only: :show
    resource :worker, only: :show
    resource :gate, only: :show
    resources :runs, only: :show
    resources :jobs, only: :show
    resource :track_record, only: :show, path: "record" # the record's page
    resources :work_items, only: :show, path: "work"
  end
  reads.call
  scope "samples", as: "sample", defaults: { world: "samples" }, &reads

  resources :jobs, only: :create
  resources :budgets, only: :index
  resources :proposals, only: [] do
    resource :problem, only: %i[create destroy]
  end
  resources :work_items, only: [] do
    post :retry, on: :member
  end
end
