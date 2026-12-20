# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_19_000001) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "job_records", force: :cascade do |t|
    t.string "started_by", null: false
    t.boolean "dry", default: false, null: false
    t.string "harness_commit"
    t.text "problem"
    t.jsonb "projects", default: [], null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "started_by_person"
    t.index ["started_at"], name: "index_job_records_on_started_at"
  end

  create_table "projects", force: :cascade do |t|
    t.string "name", null: false
    t.string "owner", null: false
    t.string "repo", null: false
    t.decimal "monthly_budget_usd", precision: 10, scale: 2, default: "10.0", null: false
    t.decimal "run_budget_usd", precision: 10, scale: 2, default: "2.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "public_name"
    t.index ["name"], name: "index_projects_on_name", unique: true
  end

  create_table "proposals", force: :cascade do |t|
    t.string "project", null: false
    t.integer "number", null: false
    t.string "url", null: false
    t.string "title", null: false
    t.string "state", null: false
    t.boolean "overtaken"
    t.integer "tier"
    t.string "size"
    t.boolean "by_model"
    t.datetime "opened_at"
    t.datetime "merged_at"
    t.datetime "closed_at"
    t.boolean "edited"
    t.datetime "settled_at"
    t.string "problem_found_by"
    t.string "problem"
    t.string "problem_person"
    t.datetime "problem_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project", "number"], name: "index_proposals_on_project_and_number", unique: true
  end

  create_table "run_events", force: :cascade do |t|
    t.bigint "run_id", null: false
    t.integer "seq", null: false
    t.string "source", null: false
    t.string "kind", null: false
    t.text "summary", null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "at", null: false
    t.index ["run_id", "seq"], name: "index_run_events_on_run_id_and_seq", unique: true
  end

  create_table "runs", force: :cascade do |t|
    t.string "kind", null: false
    t.string "state", default: "running", null: false
    t.string "outcome"
    t.string "record"
    t.string "base_commit"
    t.integer "tier"
    t.decimal "cost_usd", precision: 10, scale: 4, default: "0.0", null: false
    t.text "detail"
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "project", null: false
    t.datetime "lease_expires_at"
    t.string "was", default: "queued", null: false
    t.decimal "budget_usd", precision: 10, scale: 2, default: "0.0", null: false
    t.string "model"
    t.string "agent_version"
    t.string "prompt_version"
    t.string "policy_version"
    t.string "harness_commit"
    t.string "pushed_commit"
    t.string "ci_state"
    t.jsonb "ci_checks", default: [], null: false
    t.datetime "ci_read_at"
    t.index ["project", "state"], name: "index_runs_on_project_and_state"
  end

  create_table "runs_work_items", id: false, force: :cascade do |t|
    t.bigint "run_id", null: false
    t.bigint "work_item_id", null: false
    t.index ["run_id"], name: "index_runs_work_items_on_run_id"
    t.index ["work_item_id", "run_id"], name: "index_runs_work_items_on_work_item_id_and_run_id", unique: true
  end

  create_table "sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  create_table "work_items", force: :cascade do |t|
    t.string "key", null: false
    t.string "project", null: false
    t.string "job_type", null: false
    t.string "state", default: "queued", null: false
    t.integer "tier"
    t.string "title", null: false
    t.text "reason"
    t.jsonb "facts", default: {}, null: false
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "pull_number"
    t.string "pull_url"
    t.integer "pull_behind"
    t.jsonb "retries", default: [], null: false
    t.index ["key"], name: "index_work_items_on_key", unique: true
    t.index ["state"], name: "index_work_items_on_state"
  end

  add_foreign_key "run_events", "runs"
  add_foreign_key "sessions", "users"
end
