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

ActiveRecord::Schema[7.1].define(version: 2026_12_14_190000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_stat_statements"
  enable_extension "pg_trgm"
  enable_extension "pgcrypto"
  enable_extension "plpgsql"
  enable_extension "uuid-ossp"

  # Custom types defined in this database.
  # Note that some types may not work with other database engines. Be careful if changing database.
  create_enum "contact_type_enum", ["person", "company", "group"]

  create_table "access_tokens", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", limit: 255, null: false
    t.string "owner_type"
    t.string "scopes", null: false
    t.uuid "owner_id"
    t.string "token"
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.uuid "issued_id"
    t.index ["issued_id"], name: "index_access_tokens_on_issued_id"
    t.index ["owner_type", "owner_id"], name: "index_access_tokens_on_owner_type_and_owner_id"
    t.index ["token"], name: "index_access_tokens_on_token", unique: true
  end

  create_table "action_mailbox_inbound_emails", force: :cascade do |t|
    t.integer "status", default: 0, null: false
    t.string "message_id", null: false
    t.string "message_checksum", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["message_id", "message_checksum"], name: "index_action_mailbox_inbound_emails_uniqueness", unique: true
  end

  create_table "active_storage_attachments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.uuid "record_id", null: false
    t.uuid "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "agent_bot_inboxes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id"
    t.uuid "agent_bot_id"
    t.integer "status", default: 0
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "allowed_conversation_statuses", default: [], null: false
    t.jsonb "allowed_label_ids", default: [], null: false
    t.boolean "facebook_comment_replies_enabled", default: false, null: false
    t.uuid "facebook_comment_agent_bot_id"
    t.jsonb "ignored_label_ids", default: [], null: false
    t.string "facebook_interaction_type", default: "both", null: false
    t.jsonb "facebook_allowed_post_ids", default: [], null: false
    t.boolean "moderation_enabled", default: false, null: false
    t.jsonb "explicit_words_filter", default: [], null: false
    t.boolean "sentiment_analysis_enabled", default: false, null: false
    t.boolean "auto_approve_responses", default: false, null: false
    t.boolean "auto_reject_explicit_words", default: false, null: false
    t.boolean "auto_reject_offensive_sentiment", default: false, null: false
    t.boolean "audio_transcription_enabled", default: false, null: false
    t.jsonb "failure_watch", default: {}, null: false
    t.jsonb "reply_pacing", default: {}, null: false
    t.index ["allowed_conversation_statuses"], name: "index_agent_bot_inboxes_on_allowed_conversation_statuses", using: :gin
    t.index ["allowed_label_ids"], name: "index_agent_bot_inboxes_on_allowed_label_ids", using: :gin
    t.index ["auto_reject_explicit_words"], name: "index_agent_bot_inboxes_on_auto_reject_explicit_words"
    t.index ["auto_reject_offensive_sentiment"], name: "index_agent_bot_inboxes_on_auto_reject_offensive_sentiment"
    t.index ["explicit_words_filter"], name: "index_agent_bot_inboxes_on_explicit_words_filter", using: :gin
    t.index ["facebook_allowed_post_ids"], name: "index_agent_bot_inboxes_on_facebook_allowed_post_ids", using: :gin
    t.index ["facebook_comment_agent_bot_id"], name: "index_agent_bot_inboxes_on_facebook_comment_agent_bot_id"
    t.index ["facebook_interaction_type"], name: "index_agent_bot_inboxes_on_facebook_interaction_type"
    t.index ["ignored_label_ids"], name: "index_agent_bot_inboxes_on_ignored_label_ids", using: :gin
    t.index ["moderation_enabled"], name: "index_agent_bot_inboxes_on_moderation_enabled"
  end

  create_table "agent_bots", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name"
    t.string "description"
    t.string "outgoing_url"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "bot_type", default: 0
    t.jsonb "bot_config", default: {}
    t.string "api_key"
    t.string "bot_provider", default: "webhook", null: false
    t.text "message_signature"
    t.boolean "text_segmentation_enabled", default: false, null: false
    t.integer "text_segmentation_limit", default: 300
    t.integer "text_segmentation_min_size", default: 50
    t.decimal "delay_per_character", precision: 8, scale: 2, default: "50.0"
    t.integer "debounce_time", default: 5, null: false
  end

  create_table "ai_agent_products", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ai_agent_id", null: false
    t.uuid "product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_agent_id", "product_id"], name: "index_ai_agent_products_unique", unique: true
    t.index ["ai_agent_id"], name: "index_ai_agent_products_on_ai_agent_id"
    t.index ["product_id"], name: "index_ai_agent_products_on_product_id"
  end

  create_table "alembic_version", primary_key: "version_num", id: { type: :string, limit: 32 }, force: :cascade do |t|
  end

  create_table "app_states", primary_key: "app_name", id: { type: :string, limit: 128 }, force: :cascade do |t|
    t.jsonb "state", null: false
    t.datetime "update_time", precision: nil, null: false
  end

  create_table "attachments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.integer "file_type", default: 0
    t.string "external_url"
    t.float "coordinates_lat", default: 0.0
    t.float "coordinates_long", default: 0.0
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "fallback_title"
    t.string "extension"
    t.jsonb "meta", default: {}
    t.string "attachable_type"
    t.uuid "attachable_id"
    t.index ["attachable_type", "attachable_id"], name: "index_attachments_on_attachable_type_and_attachable_id"
  end

  create_table "automation_rule_runs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "automation_rule_id", null: false
    t.string "event_name", null: false
    t.string "status", null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.integer "duration_ms"
    t.text "error_message"
    t.jsonb "payload", default: {}
    t.jsonb "steps", default: []
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["automation_rule_id", "started_at"], name: "index_automation_rule_runs_on_rule_and_started_at", order: { started_at: :desc }
    t.index ["automation_rule_id"], name: "index_automation_rule_runs_on_automation_rule_id"
    t.index ["started_at"], name: "index_automation_rule_runs_on_started_at"
    t.index ["status"], name: "index_automation_rule_runs_on_status"
  end

  create_table "automation_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.string "event_name", null: false
    t.jsonb "conditions", default: "{}", null: false
    t.jsonb "actions", default: "{}", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "active", default: true, null: false
    t.string "mode", default: "simple", null: false
    t.jsonb "flow_data"
    t.index ["flow_data"], name: "index_automation_rules_on_flow_data", using: :gin
    t.index ["mode"], name: "index_automation_rules_on_mode"
  end

  create_table "automation_sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.uuid "automation_id", null: false
    t.uuid "entry_message_id"
    t.string "state", null: false
    t.string "typebot_session_id"
    t.string "token", null: false
    t.jsonb "options", default: [], null: false
    t.jsonb "answers", default: [], null: false
    t.string "result"
    t.datetime "typed_at"
    t.string "provider_id"
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "data", default: {}, null: false
    t.string "input_kind"
    t.text "prompt"
    t.string "notice"
    t.integer "invalid_count", default: 0, null: false
    t.integer "reminders_sent", default: 0, null: false
    t.datetime "last_inbound_at"
    t.string "input_id"
    t.text "reminder_question"
    t.jsonb "signals", default: {}, null: false
    t.datetime "abandon_notified_at"
    t.integer "abandon_tries", default: 0, null: false
    t.datetime "ai_since"
    t.datetime "last_reminder_at"
    t.integer "ai_unclear_count", default: 0, null: false
    t.jsonb "ai_facts", default: {}, null: false
    t.index ["automation_id"], name: "index_automation_sessions_on_automation_id"
    t.index ["conversation_id"], name: "index_automation_sessions_on_conversation_id"
    t.index ["conversation_id"], name: "index_automation_sessions_one_open_per_conversation", unique: true, where: "((state)::text = ANY (ARRAY[('pending'::character varying)::text, ('inflight'::character varying)::text, ('waiting'::character varying)::text]))"
    t.index ["entry_message_id"], name: "index_automation_sessions_on_entry_message_id"
    t.index ["state", "expires_at"], name: "index_automation_sessions_on_state_and_expires_at"
  end

  create_table "automations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "client"
    t.uuid "inbox_id", null: false
    t.jsonb "trigger", default: {}, null: false
    t.integer "priority", default: 100, null: false
    t.string "typebot_public_id"
    t.jsonb "actions", default: {}, null: false
    t.integer "wait_seconds", default: 600, null: false
    t.integer "expiry_seconds", default: 86400, null: false
    t.boolean "ai_handoff", default: false, null: false
    t.jsonb "test_numbers", default: [], null: false
    t.string "status", default: "draft", null: false
    t.datetime "activated_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "settings", default: {}, null: false
    t.index ["inbox_id", "status", "priority"], name: "index_automations_on_inbox_id_and_status_and_priority"
    t.index ["inbox_id"], name: "index_automations_on_inbox_id"
  end

  create_table "canned_responses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "short_code"
    t.text "content"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "channel_api", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "webhook_url"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "identifier"
    t.string "hmac_token"
    t.boolean "hmac_mandatory", default: false
    t.jsonb "additional_attributes", default: {}
    t.index ["hmac_token"], name: "index_channel_api_on_hmac_token", unique: true
    t.index ["identifier"], name: "index_channel_api_on_identifier", unique: true
  end

  create_table "channel_email", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "email", null: false
    t.string "forward_to_email", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "imap_enabled", default: false
    t.string "imap_address", default: ""
    t.integer "imap_port", default: 0
    t.string "imap_login", default: ""
    t.string "imap_password", default: ""
    t.boolean "imap_enable_ssl", default: true
    t.boolean "smtp_enabled", default: false
    t.string "smtp_address", default: ""
    t.integer "smtp_port", default: 0
    t.string "smtp_login", default: ""
    t.string "smtp_password", default: ""
    t.string "smtp_domain", default: ""
    t.boolean "smtp_enable_starttls_auto", default: true
    t.string "smtp_authentication", default: "login"
    t.string "smtp_openssl_verify_mode", default: "none"
    t.boolean "smtp_enable_ssl_tls", default: false
    t.jsonb "provider_config", default: {}
    t.string "provider"
    t.text "email_signature"
    t.index ["email"], name: "index_channel_email_on_email", unique: true
    t.index ["forward_to_email"], name: "index_channel_email_on_forward_to_email", unique: true
  end

  create_table "channel_facebook_pages", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "page_id", null: false
    t.string "user_access_token", null: false
    t.string "page_access_token", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "instagram_id"
    t.jsonb "evolution_hub_meta", default: {}, null: false
    t.index ["page_id"], name: "index_channel_facebook_pages_on_page_id", unique: true
  end

  create_table "channel_instagram", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "access_token", null: false
    t.datetime "expires_at", precision: nil, null: false
    t.string "instagram_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "evolution_hub_meta", default: {}, null: false
    t.index ["instagram_id"], name: "index_channel_instagram_on_instagram_id", unique: true
  end

  create_table "channel_line", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "line_channel_id", null: false
    t.string "line_channel_secret", null: false
    t.string "line_channel_token", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["line_channel_id"], name: "index_channel_line_on_line_channel_id", unique: true
  end

  create_table "channel_sendgrid", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.text "api_key_encrypted", null: false
    t.string "from_email", null: false
    t.string "from_name"
    t.string "reply_to"
    t.string "sender_domain"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "webhook_registration_status", default: "pending", null: false
    t.text "email_signature"
    t.index ["from_email"], name: "index_channel_sendgrid_on_from_email"
  end

  create_table "channel_sms", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "phone_number", null: false
    t.string "provider", default: "default"
    t.jsonb "provider_config", default: {}
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["phone_number"], name: "index_channel_sms_on_phone_number", unique: true
  end

  create_table "channel_telegram", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "bot_name"
    t.string "bot_token", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["bot_token"], name: "index_channel_telegram_on_bot_token", unique: true
  end

  create_table "channel_twilio_sms", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "phone_number"
    t.string "auth_token", null: false
    t.string "account_sid", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "medium", default: 0
    t.string "messaging_service_sid"
    t.string "api_key_sid"
    t.index ["account_sid", "phone_number"], name: "index_channel_twilio_sms_on_account_sid_and_phone_number", unique: true
    t.index ["messaging_service_sid"], name: "index_channel_twilio_sms_on_messaging_service_sid", unique: true
    t.index ["phone_number"], name: "index_channel_twilio_sms_on_phone_number", unique: true
  end

  create_table "channel_twitter_profiles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "profile_id", null: false
    t.string "twitter_access_token", null: false
    t.string "twitter_access_token_secret", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "tweets_enabled", default: true
    t.index ["profile_id"], name: "index_channel_twitter_profiles_on_profile_id", unique: true
  end

  create_table "channel_web_widgets", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "website_url"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "website_token"
    t.string "widget_color", default: "#1f93ff"
    t.string "welcome_title"
    t.string "welcome_tagline"
    t.integer "feature_flags", default: 7, null: false
    t.integer "reply_time", default: 0
    t.string "hmac_token"
    t.boolean "pre_chat_form_enabled", default: false
    t.jsonb "pre_chat_form_options", default: {}
    t.boolean "hmac_mandatory", default: false
    t.boolean "continuity_via_email", default: true, null: false
    t.string "locale"
    t.index ["hmac_token"], name: "index_channel_web_widgets_on_hmac_token", unique: true
    t.index ["website_token"], name: "index_channel_web_widgets_on_website_token", unique: true
  end

  create_table "channel_whatsapp", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "phone_number", null: false
    t.string "provider", default: "default"
    t.jsonb "provider_config", default: {}
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "provider_connection", default: {}
    t.index ["phone_number"], name: "index_channel_whatsapp_on_phone_number", unique: true
  end

  create_table "chat_pages", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "slug", limit: 255, null: false
    t.string "title", limit: 255
    t.text "description"
    t.jsonb "appearance", default: {}, null: false
    t.string "website_token", null: false
    t.boolean "published", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["published"], name: "index_chat_pages_on_published"
    t.index ["slug"], name: "index_chat_pages_on_slug", unique: true
    t.index ["website_token"], name: "index_chat_pages_on_website_token"
    t.check_constraint "slug::text <> ''::text", name: "chat_pages_slug_not_empty"
    t.check_constraint "website_token::text <> ''::text", name: "chat_pages_website_token_not_empty"
  end

  create_table "contact_companies", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "contact_id", null: false
    t.uuid "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.index ["company_id", "contact_id"], name: "index_contact_companies_on_company_id_and_contact_id"
    t.index ["contact_id", "company_id"], name: "index_contact_companies_on_contact_id_and_company_id", unique: true
    t.index ["deleted_at"], name: "index_contact_companies_on_deleted_at"
  end

  create_table "contact_inboxes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "contact_id"
    t.uuid "inbox_id"
    t.string "source_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "hmac_verified", default: false
    t.string "pubsub_token"
    t.text "bsuid"
    t.text "whatsapp_username"
    t.index ["contact_id"], name: "idx_contact_inboxes_contact_id", where: "(contact_id IS NOT NULL)"
    t.index ["contact_id"], name: "index_contact_inboxes_on_contact_id"
    t.index ["inbox_id", "bsuid"], name: "index_contact_inboxes_on_inbox_id_and_bsuid", unique: true, where: "(bsuid IS NOT NULL)"
    t.index ["inbox_id", "source_id"], name: "index_contact_inboxes_on_inbox_id_and_source_id", unique: true
    t.index ["inbox_id"], name: "index_contact_inboxes_on_inbox_id"
    t.index ["pubsub_token"], name: "index_contact_inboxes_on_pubsub_token", unique: true
    t.index ["source_id"], name: "index_contact_inboxes_on_source_id"
  end

  create_table "contacts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", default: ""
    t.string "email"
    t.string "phone_number"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "additional_attributes", default: {}
    t.string "identifier"
    t.jsonb "custom_attributes", default: {}
    t.datetime "last_activity_at", precision: nil
    t.integer "contact_type", default: 0
    t.string "middle_name", default: ""
    t.string "last_name", default: ""
    t.string "location", default: ""
    t.string "country_code", default: ""
    t.boolean "blocked", default: false, null: false
    t.enum "type", default: "person", null: false, enum_type: "contact_type_enum"
    t.string "tax_id", limit: 14
    t.string "website"
    t.string "industry"
    t.boolean "email_suppressed", default: false, null: false
    t.string "email_suppression_reason"
    t.index ["blocked"], name: "index_contacts_on_blocked"
    t.index ["email"], name: "uniq_email_per_account_contact", unique: true
    t.index ["id"], name: "idx_contacts_with_identity", where: "(((email)::text <> ''::text) OR ((phone_number)::text <> ''::text) OR ((identifier)::text <> ''::text))"
    t.index ["identifier"], name: "uniq_identifier_per_account_contact", unique: true
    t.index ["last_activity_at"], name: "index_contacts_on_last_activity_at", order: "DESC NULLS LAST"
    t.index ["name", "email", "phone_number", "identifier"], name: "index_contacts_on_name_email_phone_number_identifier", opclass: :gin_trgm_ops, using: :gin
    t.index ["name", "type", "id"], name: "idx_contacts_name_type_resolved", where: "(((email)::text <> ''::text) OR ((phone_number)::text <> ''::text) OR ((identifier)::text <> ''::text))"
    t.index ["phone_number"], name: "index_contacts_on_phone_number"
    t.index ["tax_id"], name: "index_contacts_on_tax_id", unique: true, where: "(tax_id IS NOT NULL)"
    t.index ["type"], name: "index_contacts_on_type"
  end

  create_table "conversation_participants", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "conversation_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["conversation_id"], name: "index_conversation_participants_on_conversation_id"
    t.index ["user_id", "conversation_id"], name: "index_conversation_participants_on_user_id_and_conversation_id", unique: true
    t.index ["user_id"], name: "index_conversation_participants_on_user_id"
  end

  create_table "conversations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.integer "status", default: 0, null: false
    t.uuid "assignee_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.uuid "contact_id"
    t.integer "display_id", null: false
    t.datetime "contact_last_seen_at", precision: nil
    t.datetime "agent_last_seen_at", precision: nil
    t.jsonb "additional_attributes", default: {}
    t.uuid "contact_inbox_id"
    t.uuid "uuid", default: -> { "gen_random_uuid()" }, null: false
    t.string "identifier"
    t.datetime "last_activity_at", precision: nil, default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.uuid "team_id"
    t.datetime "snoozed_until", precision: nil
    t.jsonb "custom_attributes", default: {}
    t.datetime "assignee_last_seen_at", precision: nil
    t.datetime "first_reply_created_at", precision: nil
    t.integer "priority"
    t.datetime "waiting_since", precision: nil
    t.text "cached_label_list"
    t.integer "source", default: 0, null: false
    t.index ["assignee_id", "status", "last_activity_at"], name: "index_conversations_on_assignee_status_last_activity", order: { last_activity_at: "DESC NULLS LAST" }
    t.index ["assignee_id"], name: "index_conversations_on_assignee_id"
    t.index ["contact_id"], name: "index_conversations_on_contact_id"
    t.index ["contact_inbox_id"], name: "index_conversations_on_contact_inbox_id"
    t.index ["display_id"], name: "index_conversations_on_display_id", unique: true
    t.index ["first_reply_created_at"], name: "index_conversations_on_first_reply_created_at"
    t.index ["inbox_id", "status", "assignee_id"], name: "conv_inbid_stat_asgnid_idx"
    t.index ["inbox_id", "status", "last_activity_at"], name: "index_conversations_on_inbox_status_last_activity", order: { last_activity_at: "DESC NULLS LAST" }
    t.index ["inbox_id"], name: "index_conversations_on_inbox_id"
    t.index ["priority"], name: "index_conversations_on_priority"
    t.index ["status", "last_activity_at"], name: "index_conversations_on_status_last_activity", order: { last_activity_at: "DESC NULLS LAST" }
    t.index ["status", "priority"], name: "index_conversations_on_status_and_priority"
    t.index ["status"], name: "index_conversations_on_status"
    t.index ["team_id"], name: "index_conversations_on_team_id"
    t.index ["uuid"], name: "index_conversations_on_uuid", unique: true
    t.index ["waiting_since"], name: "index_conversations_on_waiting_since"
  end

  create_table "cra_qualification_sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.uuid "entry_message_id"
    t.string "state", null: false
    t.string "step", null: false
    t.string "token", null: false
    t.string "provider_id"
    t.boolean "qualified", default: false, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_cra_qualification_sessions_on_conversation_id", unique: true
    t.index ["entry_message_id"], name: "index_cra_qualification_sessions_on_entry_message_id"
    t.index ["state", "expires_at"], name: "index_cra_qualification_sessions_on_state_and_expires_at"
  end

  create_table "cra_tracking_ad_matches", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "ad_id", null: false
    t.uuid "scope_event_id", null: false
    t.datetime "projected_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ad_id"], name: "index_cra_tracking_ad_matches_on_ad_id"
    t.index ["scope_event_id"], name: "index_cra_tracking_ad_matches_on_scope_event_id", unique: true
  end

  create_table "cra_tracking_ads", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "ad_id", limit: 30, null: false
    t.string "status", default: "pending", null: false
    t.jsonb "resolution", default: {}, null: false
    t.integer "attempt_count", default: 0, null: false
    t.datetime "next_attempt_at", null: false
    t.datetime "resolved_at"
    t.datetime "cooldown_until"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ad_id"], name: "index_cra_tracking_ads_on_ad_id", unique: true
    t.index ["cooldown_until"], name: "index_cra_tracking_ads_on_cooldown_until", where: "(cooldown_until IS NOT NULL)"
    t.index ["status", "next_attempt_at"], name: "idx_cra_tracking_ads_due"
  end

  create_table "cra_tracking_candidates", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "message_id", null: false
    t.string "visitor_key", limit: 64
    t.datetime "occurred_at", null: false
    t.datetime "next_check_at", null: false
    t.string "status", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "ad_id", limit: 30
    t.index ["message_id"], name: "index_cra_tracking_candidates_on_message_id", unique: true
    t.index ["next_check_at"], name: "idx_cra_tracking_candidates_ready", where: "((status)::text = 'pending'::text)"
    t.index ["visitor_key"], name: "idx_cra_tracking_candidates_visitor", where: "((status)::text = 'pending'::text)"
    t.check_constraint "num_nonnulls(visitor_key, ad_id) = 1", name: "cra_tracking_candidates_one_signal"
  end

  create_table "cra_tracking_intake_receipts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "event_id", null: false
    t.string "fingerprint", limit: 64, null: false
    t.datetime "created_at", null: false
    t.index ["event_id"], name: "index_cra_tracking_intake_receipts_on_event_id", unique: true
  end

  create_table "cra_tracking_site_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "visitor_id", null: false
    t.uuid "event_id", null: false
    t.string "kind", null: false
    t.string "fingerprint", limit: 64, null: false
    t.string "path", limit: 500
    t.boolean "ads", default: false, null: false
    t.jsonb "last_touch", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["event_id"], name: "index_cra_tracking_site_events_on_event_id", unique: true
    t.index ["visitor_id", "kind", "occurred_at"], name: "idx_cra_tracking_site_event_attribution"
  end

  create_table "cra_tracking_site_visitors", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "visitor_key", limit: 64, null: false
    t.boolean "analytics", default: false, null: false
    t.boolean "ads", default: false, null: false
    t.string "consent_version", limit: 100
    t.datetime "consented_at"
    t.datetime "revoked_at"
    t.datetime "expires_at", null: false
    t.jsonb "first_touch", default: {}, null: false
    t.jsonb "last_touch", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["visitor_key"], name: "index_cra_tracking_site_visitors_on_visitor_key", unique: true
  end

  create_table "crm_forms", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", limit: 255, null: false
    t.string "slug", limit: 255, null: false
    t.string "title", limit: 255
    t.text "description"
    t.jsonb "appearance", default: {}, null: false
    t.jsonb "fields", default: [], null: false
    t.jsonb "routing_rules", default: [], null: false
    t.uuid "default_pipeline_id", null: false
    t.uuid "default_stage_id"
    t.boolean "published", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["fields"], name: "index_crm_forms_on_fields", using: :gin
    t.index ["published"], name: "index_crm_forms_on_published"
    t.index ["routing_rules"], name: "index_crm_forms_on_routing_rules", using: :gin
    t.index ["slug"], name: "index_crm_forms_on_slug", unique: true
    t.check_constraint "name::text <> ''::text", name: "crm_forms_name_not_empty"
    t.check_constraint "slug::text <> ''::text", name: "crm_forms_slug_not_empty"
  end

  create_table "csat_survey_responses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.uuid "message_id", null: false
    t.integer "rating", null: false
    t.text "feedback_message"
    t.uuid "contact_id", null: false
    t.uuid "assigned_agent_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["assigned_agent_id"], name: "index_csat_survey_responses_on_assigned_agent_id"
    t.index ["contact_id"], name: "index_csat_survey_responses_on_contact_id"
    t.index ["conversation_id"], name: "index_csat_survey_responses_on_conversation_id"
    t.index ["message_id"], name: "index_csat_survey_responses_on_message_id", unique: true
  end

  create_table "custom_attribute_definitions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "attribute_display_name"
    t.string "attribute_key"
    t.integer "attribute_display_type", default: 0
    t.integer "default_value"
    t.integer "attribute_model", default: 0
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.text "attribute_description"
    t.jsonb "attribute_values", default: []
    t.string "regex_pattern"
    t.string "regex_cue"
    t.index ["attribute_key", "attribute_model"], name: "attribute_key_model_index", unique: true
  end

  create_table "custom_filters", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.integer "filter_type", default: 0, null: false
    t.jsonb "query", default: "{}", null: false
    t.uuid "user_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["user_id"], name: "index_custom_filters_on_user_id"
  end

  create_table "dashboard_apps", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "title", null: false
    t.jsonb "content", default: []
    t.uuid "user_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "display_type", default: "conversation"
    t.string "sidebar_menu", default: "conversations"
    t.string "sidebar_position", default: "after"
    t.index ["user_id"], name: "index_dashboard_apps_on_user_id"
  end

  create_table "data_imports", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "data_type", null: false
    t.integer "status", default: 0, null: false
    t.text "processing_errors"
    t.integer "total_records"
    t.integer "processed_records"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "data_privacy_consents", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "consent_type", null: false
    t.boolean "granted", default: false, null: false
    t.datetime "granted_at"
    t.datetime "revoked_at"
    t.string "ip_address"
    t.text "user_agent"
    t.jsonb "details", default: {}
    t.string "legal_basis"
    t.text "purpose_description"
    t.datetime "expires_at"
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.index ["consent_type"], name: "index_data_privacy_consents_on_consent_type"
    t.index ["expires_at"], name: "index_data_privacy_consents_on_expires_at"
    t.index ["granted"], name: "index_data_privacy_consents_on_granted"
    t.index ["granted_at"], name: "index_data_privacy_consents_on_granted_at"
    t.index ["user_id", "consent_type"], name: "index_data_privacy_consents_on_user_id_and_consent_type", unique: true
    t.index ["user_id"], name: "index_data_privacy_consents_on_user_id"
  end

  create_table "deal_contacts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "contact_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_id"], name: "index_deal_contacts_on_contact_id"
    t.index ["pipeline_item_id", "contact_id"], name: "index_deal_contacts_on_pipeline_item_id_and_contact_id", unique: true
  end

  create_table "deal_conversations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "conversation_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_deal_conversations_on_conversation_id"
    t.index ["pipeline_item_id", "conversation_id"], name: "index_deal_conversations_unique", unique: true
  end

  create_table "deal_history_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "actor_id"
    t.string "action", null: false
    t.string "source", default: "system", null: false
    t.jsonb "change_set", default: {}, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.index ["actor_id"], name: "index_deal_history_events_on_actor_id"
    t.index ["pipeline_item_id", "created_at"], name: "index_deal_history_on_deal_and_created_at"
    t.index ["pipeline_item_id"], name: "index_deal_history_events_on_pipeline_item_id"
  end

  create_table "facebook_comment_moderations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.uuid "message_id", null: false
    t.string "comment_id", null: false
    t.string "moderation_type", null: false
    t.string "status", default: "pending", null: false
    t.string "action_type", null: false
    t.text "response_content"
    t.text "rejection_reason"
    t.uuid "moderated_by_id"
    t.datetime "moderated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "sentiment_offensive", default: false, null: false
    t.float "sentiment_confidence", default: 0.0, null: false
    t.text "sentiment_reason"
    t.index ["comment_id"], name: "index_facebook_comment_moderations_on_comment_id"
    t.index ["conversation_id"], name: "index_facebook_comment_moderations_on_conversation_id"
    t.index ["message_id"], name: "index_facebook_comment_moderations_on_message_id"
    t.index ["moderated_by_id"], name: "index_facebook_comment_moderations_on_moderated_by_id"
    t.index ["moderation_type"], name: "index_facebook_comment_moderations_on_moderation_type"
    t.index ["status", "moderation_type"], name: "idx_on_status_moderation_type_4dd0516d2b"
    t.index ["status"], name: "index_facebook_comment_moderations_on_status"
  end

  create_table "inactivity_action_executions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.uuid "agent_bot_id", null: false
    t.integer "action_index", null: false
    t.datetime "executed_at", null: false
    t.jsonb "action_config", default: {}
    t.string "action_type"
    t.text "message_sent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_bot_id"], name: "index_inactivity_action_executions_on_agent_bot_id"
    t.index ["conversation_id", "action_index"], name: "index_inactivity_executions_on_conv_and_action", unique: true
    t.index ["conversation_id"], name: "index_inactivity_action_executions_on_conversation_id"
    t.index ["executed_at"], name: "index_inactivity_action_executions_on_executed_at"
  end

  create_table "inbox_members", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "inbox_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["inbox_id", "user_id"], name: "index_inbox_members_on_inbox_id_and_user_id", unique: true
    t.index ["inbox_id"], name: "index_inbox_members_on_inbox_id"
  end

  create_table "inboxes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "channel_id", null: false
    t.string "name", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "channel_type"
    t.boolean "enable_auto_assignment", default: true
    t.boolean "greeting_enabled", default: false
    t.string "greeting_message"
    t.string "email_address"
    t.boolean "working_hours_enabled", default: false
    t.string "out_of_office_message"
    t.string "timezone", default: "UTC"
    t.boolean "enable_email_collect", default: true
    t.boolean "csat_survey_enabled", default: false
    t.boolean "allow_messages_after_resolved", default: true
    t.jsonb "auto_assignment_config", default: {}
    t.boolean "lock_to_single_conversation", default: false, null: false
    t.jsonb "csat_config", default: {}
    t.integer "sender_name_type", default: 0, null: false
    t.string "business_name"
    t.string "display_name"
    t.string "default_conversation_status"
    t.uuid "greeting_message_template_id"
    t.uuid "out_of_office_message_template_id"
    t.index ["channel_id", "channel_type"], name: "index_inboxes_on_channel_id_and_channel_type"
    t.index ["default_conversation_status"], name: "index_inboxes_on_default_conversation_status"
  end

  create_table "instagram_amh_deliveries", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbound_event_id", null: false
    t.uuid "proof_id", null: false
    t.string "version_id", null: false
    t.string "state", default: "pending", null: false
    t.string "reason"
    t.text "encrypted_receipt"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "prompt_state", default: "pending", null: false
    t.text "encrypted_prompt_receipt"
    t.datetime "prompt_accepted_at"
    t.datetime "prompt_expires_at"
    t.datetime "confirmation_received_at"
    t.uuid "confirmation_event_id"
    t.string "like_state", default: "not_requested", null: false
    t.string "like_reason"
    t.text "encrypted_like_receipt"
    t.datetime "like_requested_at"
    t.datetime "like_accepted_at"
    t.string "public_reply_state", default: "not_requested", null: false
    t.string "public_reply_reason"
    t.text "encrypted_public_reply_receipt"
    t.datetime "public_reply_requested_at"
    t.datetime "public_reply_accepted_at"
    t.string "resolved_material"
    t.string "routing_source"
    t.integer "public_reply_variant"
    t.jsonb "execution_trace", default: [], null: false
    t.string "graph_cursor"
    t.index ["confirmation_event_id"], name: "index_instagram_amh_deliveries_on_confirmation_event_id", unique: true
    t.index ["inbound_event_id"], name: "index_instagram_amh_deliveries_on_inbound_event_id", unique: true
    t.index ["proof_id"], name: "index_instagram_amh_deliveries_on_proof_id"
    t.index ["state", "created_at"], name: "index_instagram_amh_deliveries_on_state_and_created_at"
  end

  create_table "instagram_amh_inbound_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "event_key", limit: 64, null: false
    t.text "encrypted_contract", null: false
    t.string "state", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "encrypted_routing_context"
    t.index ["event_key"], name: "index_instagram_amh_inbound_events_on_event_key", unique: true
    t.index ["inbox_id", "created_at", "id"], name: "index_instagram_amh_inbox_recent"
    t.index ["inbox_id"], name: "index_instagram_amh_inbound_events_on_inbox_id"
    t.index ["state", "created_at"], name: "index_instagram_amh_pending"
  end

  create_table "instagram_amh_short_links", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "code_hash", limit: 64, null: false
    t.string "event_hash", limit: 64, null: false
    t.string "material", null: false
    t.string "graph_digest", null: false
    t.uuid "version_id", null: false
    t.text "encrypted_payload"
    t.datetime "expires_at", null: false
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code_hash"], name: "index_instagram_amh_short_links_on_code_hash", unique: true
    t.index ["event_hash"], name: "index_instagram_amh_short_links_on_event_hash", unique: true
    t.index ["expires_at"], name: "index_instagram_amh_short_links_on_expires_at"
    t.check_constraint "material::text = ANY (ARRAY['amh'::character varying::text, 'amh-consultorio'::character varying::text])", name: "amh_short_link_material"
  end

  create_table "instagram_amh_visual_proofs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "create_key", null: false
    t.string "name", null: false
    t.jsonb "draft", default: {}, null: false
    t.jsonb "versions", default: [], null: false
    t.jsonb "ledger", default: [], null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "active_version_id"
    t.datetime "activated_at"
    t.string "audience", default: "paused", null: false
    t.index ["create_key"], name: "index_instagram_amh_visual_proofs_on_create_key", unique: true
  end

  create_table "installation_configs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.jsonb "serialized_value", default: {}, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "locked", default: true, null: false
    t.index ["name", "created_at"], name: "index_installation_configs_on_name_and_created_at", unique: true
    t.index ["name"], name: "index_installation_configs_on_name", unique: true
  end

  create_table "integrations_hooks", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.integer "status", default: 1
    t.uuid "inbox_id"
    t.string "app_id"
    t.integer "hook_type", default: 0
    t.string "reference_id"
    t.string "access_token"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "settings", default: {}
  end

  create_table "labels", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "title"
    t.text "description"
    t.string "color", default: "#1f93ff", null: false
    t.boolean "show_on_sidebar"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["title"], name: "index_labels_on_title", unique: true
  end

  create_table "lead_acquisition_enrichments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "scope_event_id"
    t.uuid "rule_id", null: false
    t.uuid "acquisition_id", null: false
    t.bigint "revision", null: false
    t.string "digest", limit: 64, null: false
    t.jsonb "payload", default: {}, null: false
    t.string "status", limit: 20, default: "pending", null: false
    t.string "error_code", limit: 80
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["acquisition_id", "revision"], name: "idx_cra_acquisition_revision", unique: true
    t.index ["rule_id", "acquisition_id", "revision"], name: "idx_cra_enrichment_revision", unique: true
    t.index ["scope_event_id"], name: "index_lead_acquisition_enrichments_on_scope_event_id"
    t.index ["status", "created_at"], name: "idx_cra_enrichment_pending"
  end

  create_table "lead_acquisition_scope_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "scope_key", limit: 60, null: false
    t.uuid "contact_id", null: false
    t.uuid "conversation_id"
    t.uuid "message_id"
    t.string "source_key", limit: 200, null: false
    t.string "source", limit: 20, null: false
    t.jsonb "signal", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.datetime "received_at", null: false
    t.string "status", limit: 20, default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.string "error_code", limit: 80
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_id"], name: "index_lead_acquisition_scope_events_on_contact_id"
    t.index ["scope_key", "contact_id"], name: "idx_cra_scope_contact", unique: true
    t.index ["scope_key", "source_key"], name: "idx_cra_scope_source", unique: true
    t.index ["status", "received_at"], name: "idx_cra_scope_pending"
  end

  create_table "lead_automation_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "contact_id", null: false
    t.uuid "conversation_id"
    t.uuid "message_id"
    t.string "source_key", limit: 200, null: false
    t.string "source", limit: 20, null: false
    t.datetime "occurred_at", null: false
    t.datetime "received_at", null: false
    t.jsonb "signal", default: {}, null: false
    t.string "status", limit: 20, default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "processed_at"
    t.string "error_code", limit: 80
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_id"], name: "index_lead_automation_events_on_contact_id", unique: true
    t.index ["source_key"], name: "index_lead_automation_events_on_source_key", unique: true
    t.index ["status", "received_at"], name: "index_lead_automation_events_on_status_and_received_at"
  end

  create_table "lead_automation_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", limit: 120, null: false
    t.boolean "active", default: false, null: false
    t.datetime "activated_at"
    t.integer "revision", default: 1, null: false
    t.jsonb "conditions", default: {}, null: false
    t.uuid "pipeline_id", null: false
    t.uuid "pipeline_stage_id", null: false
    t.uuid "owner_id"
    t.jsonb "label_ids", default: [], null: false
    t.string "title_template", limit: 160, default: "Novo lead · {{contact_name}}", null: false
    t.string "intake_token_digest", limit: 64
    t.uuid "created_by_id"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "acquisition_scope_key", limit: 60
    t.string "enrichment_token_digest", limit: 64
    t.index ["acquisition_scope_key"], name: "idx_cra_rule_scope", unique: true, where: "((acquisition_scope_key IS NOT NULL) AND (deleted_at IS NULL))"
    t.index ["active", "deleted_at"], name: "index_lead_automation_rules_on_active_and_deleted_at"
    t.index ["pipeline_id"], name: "index_lead_automation_rules_on_pipeline_id"
  end

  create_table "lead_automation_runs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "rule_id", null: false
    t.uuid "event_id"
    t.uuid "contact_id", null: false
    t.uuid "conversation_id"
    t.uuid "deal_id"
    t.integer "rule_revision", null: false
    t.string "status", limit: 20, null: false
    t.string "reason_code", limit: 80
    t.string "source", limit: 20, null: false
    t.integer "attempts", default: 1, null: false
    t.datetime "executed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "scope_event_id"
    t.index ["rule_id", "contact_id"], name: "index_lead_automation_runs_on_rule_id_and_contact_id", unique: true
    t.index ["rule_id", "executed_at"], name: "index_lead_automation_runs_on_rule_id_and_executed_at"
    t.index ["scope_event_id"], name: "index_lead_automation_runs_on_scope_event_id"
  end

  create_table "macro_executions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "macro_id", null: false
    t.uuid "conversation_id", null: false
    t.uuid "user_id", null: false
    t.integer "status", default: 0, null: false
    t.text "error_message"
    t.jsonb "actions_result", default: []
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id", "created_at"], name: "index_macro_executions_on_conversation_id_and_created_at"
    t.index ["conversation_id"], name: "index_macro_executions_on_conversation_id"
    t.index ["macro_id"], name: "index_macro_executions_on_macro_id"
    t.index ["status"], name: "index_macro_executions_on_status"
    t.index ["user_id"], name: "index_macro_executions_on_user_id"
  end

  create_table "macros", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.integer "visibility", default: 0
    t.uuid "created_by_id"
    t.uuid "updated_by_id"
    t.jsonb "actions", default: {}, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "mentions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "conversation_id", null: false
    t.datetime "mentioned_at", precision: nil, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["conversation_id"], name: "index_mentions_on_conversation_id"
    t.index ["user_id", "conversation_id"], name: "index_mentions_on_user_id_and_conversation_id", unique: true
    t.index ["user_id"], name: "index_mentions_on_user_id"
  end

  create_table "message_templates", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "channel_type"
    t.uuid "channel_id"
    t.string "name", null: false
    t.text "content", null: false
    t.string "language", default: "pt_BR"
    t.string "category"
    t.string "template_type"
    t.jsonb "components", default: {}
    t.jsonb "variables", default: []
    t.string "media_url"
    t.string "media_type"
    t.jsonb "settings", default: {}
    t.jsonb "metadata", default: {}
    t.boolean "active", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "external_legacy_id"
    t.index ["category"], name: "idx_templates_by_category"
    t.index ["channel_type", "channel_id", "active"], name: "idx_templates_active_by_channel"
    t.index ["channel_type", "channel_id"], name: "index_message_templates_on_channel"
    t.index ["external_legacy_id"], name: "idx_message_templates_external_legacy_id", unique: true, where: "(external_legacy_id IS NOT NULL)"
    t.index ["name", "channel_type", "channel_id"], name: "idx_templates_lookup"
    t.index ["name"], name: "idx_message_templates_global_name", unique: true, where: "(channel_id IS NULL)"
    t.index ["name"], name: "idx_templates_by_name"
    t.index ["template_type"], name: "idx_templates_by_type"
  end

  create_table "messages", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.text "content"
    t.uuid "inbox_id", null: false
    t.uuid "conversation_id", null: false
    t.integer "message_type", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "private", default: false, null: false
    t.integer "status", default: 0
    t.string "source_id"
    t.integer "content_type", default: 0, null: false
    t.json "content_attributes", default: {}
    t.string "sender_type"
    t.uuid "sender_id"
    t.jsonb "external_source_ids", default: {}
    t.jsonb "additional_attributes", default: {}
    t.text "processed_message_content"
    t.float "sentiment_score", default: 0.0
    t.integer "sentiment", default: 0, null: false
    t.integer "source", default: 0, null: false
    t.index ["content"], name: "index_messages_on_content", opclass: :gin_trgm_ops, using: :gin
    t.index ["conversation_id", "created_at"], name: "idx_messages_conv_created_desc", order: { created_at: :desc }
    t.index ["conversation_id", "created_at"], name: "idx_messages_conv_created_incoming_desc", order: { created_at: :desc }, where: "(message_type = 0)"
    t.index ["conversation_id"], name: "index_messages_on_conversation_id"
    t.index ["created_at"], name: "index_messages_on_created_at"
    t.index ["inbox_id", "content_type", "created_at"], name: "index_messages_for_type_date_inbox"
    t.index ["inbox_id"], name: "index_messages_on_inbox_id"
    t.index ["sender_type", "sender_id"], name: "index_messages_on_sender_type_and_sender_id"
    t.index ["source_id"], name: "index_messages_on_source_id"
  end

  create_table "notes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.text "content", null: false
    t.uuid "contact_id", null: false
    t.uuid "user_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["contact_id"], name: "index_notes_on_contact_id"
    t.index ["user_id"], name: "index_notes_on_user_id"
  end

  create_table "notification_settings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id"
    t.integer "email_flags", default: 0, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "push_flags", default: 0, null: false
    t.index ["user_id"], name: "by_user", unique: true
  end

  create_table "notification_subscriptions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.integer "subscription_type", null: false
    t.jsonb "subscription_attributes", default: {}, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "identifier"
    t.index ["identifier"], name: "index_notification_subscriptions_on_identifier", unique: true
    t.index ["user_id"], name: "index_notification_subscriptions_on_user_id"
  end

  create_table "notifications", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.integer "notification_type", null: false
    t.string "primary_actor_type", null: false
    t.uuid "primary_actor_id", null: false
    t.string "secondary_actor_type"
    t.uuid "secondary_actor_id"
    t.datetime "read_at", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "snoozed_until", precision: nil
    t.jsonb "meta", default: {}
    t.datetime "last_activity_at", precision: nil
    t.index ["primary_actor_type", "primary_actor_id"], name: "uniq_primary_actor_per_account_notifications"
    t.index ["secondary_actor_type", "secondary_actor_id"], name: "uniq_secondary_actor_per_account_notifications"
    t.index ["user_id"], name: "index_notifications_on_user_id"
  end

  create_table "oauth_access_grants", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "resource_owner_id", null: false
    t.uuid "application_id", null: false
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "resource_owner_id"
    t.uuid "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.string "scopes"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "previous_refresh_token", default: "", null: false
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: true, null: false
    t.boolean "trusted", default: false, null: false
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "pipeline_item_products", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "product_id", null: false
    t.uuid "product_variant_id"
    t.integer "quantity", default: 1, null: false
    t.decimal "locked_unit_price", precision: 10, scale: 2, null: false
    t.string "currency", limit: 3, null: false
    t.text "notes"
    t.string "created_by_type", limit: 50
    t.uuid "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_type", "created_by_id"], name: "index_pipeline_item_products_on_creator"
    t.index ["pipeline_item_id", "product_id", "product_variant_id"], name: "index_pipeline_item_products_unique_combo"
    t.index ["pipeline_item_id"], name: "index_pipeline_item_products_on_pipeline_item_id"
    t.index ["product_id"], name: "index_pipeline_item_products_on_product_id"
    t.index ["product_variant_id"], name: "index_pipeline_item_products_on_product_variant_id"
    t.check_constraint "locked_unit_price >= 0::numeric", name: "pipeline_item_products_locked_unit_price_non_negative"
    t.check_constraint "quantity > 0", name: "pipeline_item_products_quantity_positive"
  end

  create_table "pipeline_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_id", null: false
    t.uuid "conversation_id"
    t.uuid "pipeline_stage_id", null: false
    t.uuid "assigned_by_id"
    t.jsonb "custom_fields", default: {}
    t.datetime "entered_at", precision: nil, default: -> { "CURRENT_TIMESTAMP" }
    t.datetime "completed_at", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.uuid "contact_id"
    t.string "title", null: false
    t.decimal "value", precision: 14, scale: 2, default: "0.0", null: false
    t.string "currency", limit: 3, default: "BRL", null: false
    t.text "notes"
    t.uuid "owner_id"
    t.uuid "company_id"
    t.uuid "primary_contact_id"
    t.string "deal_status", default: "open", null: false
    t.text "lost_reason"
    t.uuid "closed_by_id"
    t.datetime "follow_up_flagged_at", precision: nil
    t.datetime "follow_up_completed_at"
    t.index ["company_id"], name: "index_pipeline_items_on_company_id"
    t.index ["contact_id", "pipeline_id"], name: "index_pipeline_items_on_contact_and_pipeline"
    t.index ["contact_id"], name: "index_pipeline_items_on_contact_id"
    t.index ["conversation_id", "pipeline_id"], name: "index_pipeline_items_on_conversation_and_pipeline"
    t.index ["custom_fields"], name: "index_pipeline_items_on_custom_fields", using: :gin
    t.index ["follow_up_flagged_at"], name: "idx_pipeline_items_follow_up_flagged", where: "(follow_up_flagged_at IS NOT NULL)"
    t.index ["owner_id"], name: "index_pipeline_items_on_owner_id"
    t.index ["pipeline_id", "deal_status"], name: "idx_pipeline_items_pipeline_deal_status"
    t.index ["pipeline_id"], name: "index_pipeline_items_on_pipeline_id"
    t.index ["pipeline_stage_id"], name: "index_pipeline_items_on_pipeline_stage_id"
    t.index ["primary_contact_id"], name: "index_pipeline_items_on_primary_contact_id"
    t.check_constraint "deal_status::text = ANY (ARRAY['open'::character varying::text, 'won'::character varying::text, 'lost'::character varying::text])", name: "chk_pipeline_items_deal_status"
  end

  create_table "pipeline_service_definitions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_id", null: false
    t.string "name", limit: 255, null: false
    t.decimal "default_value", precision: 10, scale: 2, default: "0.0", null: false
    t.string "currency", limit: 3, default: "BRL"
    t.text "description"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_pipeline_service_definitions_on_active"
    t.index ["pipeline_id", "name"], name: "index_pipeline_service_definitions_on_pipeline_and_name", unique: true
    t.index ["pipeline_id"], name: "index_pipeline_service_definitions_on_pipeline_id"
  end

  create_table "pipeline_stages", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_id", null: false
    t.string "name", null: false
    t.integer "position", null: false
    t.string "color", default: "#3B82F6"
    t.integer "stage_type", default: 0
    t.jsonb "automation_rules", default: {}
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "custom_fields", default: {}, null: false
    t.jsonb "default_activities", default: [], null: false
    t.boolean "follow_up_enabled", default: true, null: false
    t.index ["custom_fields"], name: "index_pipeline_stages_on_custom_fields", using: :gin
    t.index ["pipeline_id", "position"], name: "index_pipeline_stages_on_pipeline_id_and_position", unique: true
    t.index ["pipeline_id"], name: "index_pipeline_stages_on_pipeline_id"
  end

  create_table "pipeline_tasks", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "created_by_id", null: false
    t.uuid "assigned_to_id"
    t.string "title", limit: 255, null: false
    t.text "description"
    t.datetime "due_date"
    t.integer "task_type", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.integer "priority", default: 0, null: false
    t.datetime "completed_at"
    t.jsonb "metadata", default: {}
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "parent_task_id"
    t.integer "position", default: 0, null: false
    t.integer "depth", default: 0, null: false
    t.index ["assigned_to_id", "status", "due_date"], name: "index_pipeline_tasks_on_assigned_to_id_and_status_and_due_date"
    t.index ["created_by_id"], name: "index_pipeline_tasks_on_created_by_id"
    t.index ["due_date"], name: "index_pipeline_tasks_on_due_date"
    t.index ["parent_task_id", "position"], name: "index_pipeline_tasks_on_parent_task_id_and_position"
    t.index ["parent_task_id"], name: "index_pipeline_tasks_on_parent_task_id"
    t.index ["pipeline_item_id", "parent_task_id"], name: "index_pipeline_tasks_on_pipeline_item_id_and_parent_task_id"
    t.index ["pipeline_item_id", "status"], name: "index_pipeline_tasks_on_pipeline_item_id_and_status"
    t.index ["pipeline_item_id"], name: "index_pipeline_tasks_on_pipeline_item_id"
    t.index ["status", "due_date"], name: "index_pipeline_tasks_on_pending_status_and_due_date", where: "(status = 0)"
  end

  create_table "pipeline_whatsapp_inboxes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_id", null: false
    t.uuid "inbox_id", null: false
    t.boolean "is_default", default: false, null: false
    t.boolean "is_active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["inbox_id"], name: "index_pipeline_whatsapp_inboxes_on_inbox_id"
    t.index ["pipeline_id", "inbox_id"], name: "idx_pipeline_whatsapp_inboxes_unique", unique: true
    t.index ["pipeline_id"], name: "idx_pipeline_whatsapp_inboxes_one_default", unique: true, where: "(is_default AND is_active)"
  end

  create_table "pipelines", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "created_by_id", null: false
    t.string "name", null: false
    t.text "description"
    t.string "pipeline_type", default: "custom", null: false
    t.integer "visibility", default: 0
    t.jsonb "config", default: {}
    t.boolean "is_active", default: true, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.jsonb "custom_fields", default: {}, null: false
    t.boolean "is_default", default: false, null: false
    t.jsonb "card_configuration", default: {}, null: false
    t.integer "card_configuration_revision", default: 0, null: false
    t.boolean "follow_up_enabled", default: true, null: false
    t.integer "follow_up_hours", default: 18, null: false
    t.index ["created_by_id"], name: "index_pipelines_on_created_by_id"
    t.index ["custom_fields"], name: "index_pipelines_on_custom_fields", using: :gin
    t.index ["is_default"], name: "index_pipelines_on_is_default_unique", where: "(is_default = true)"
    t.index ["name"], name: "index_pipelines_on_name", unique: true
  end

  create_table "product_variants", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "product_id", null: false
    t.string "name", limit: 255, null: false
    t.string "sku", limit: 100
    t.decimal "price_override", precision: 10, scale: 2
    t.integer "stock_quantity"
    t.jsonb "attributes_data", default: {}, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["attributes_data"], name: "index_product_variants_on_attributes_data", using: :gin
    t.index ["product_id", "name"], name: "index_product_variants_on_product_and_name", unique: true
    t.index ["product_id"], name: "index_product_variants_on_product_id"
    t.index ["sku"], name: "index_product_variants_on_sku", unique: true, where: "(sku IS NOT NULL)"
    t.check_constraint "price_override IS NULL OR price_override >= 0::numeric", name: "product_variants_price_override_non_negative"
    t.check_constraint "stock_quantity IS NULL OR stock_quantity >= 0", name: "product_variants_stock_quantity_non_negative"
  end

  create_table "products", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", limit: 255, null: false
    t.string "slug", limit: 255
    t.string "kind", limit: 20, default: "physical", null: false
    t.text "description"
    t.string "sku", limit: 100
    t.decimal "default_price", precision: 10, scale: 2, default: "0.0", null: false
    t.string "currency", limit: 3, default: "BRL", null: false
    t.string "purchase_url", limit: 2048
    t.string "status", limit: 20, default: "active", null: false
    t.integer "stock_quantity"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["kind"], name: "index_products_on_kind"
    t.index ["metadata"], name: "index_products_on_metadata", using: :gin
    t.index ["sku"], name: "index_products_on_sku", unique: true, where: "(sku IS NOT NULL)"
    t.index ["status"], name: "index_products_on_status"
    t.check_constraint "default_price >= 0::numeric", name: "products_default_price_non_negative"
    t.check_constraint "kind::text = ANY (ARRAY['physical'::character varying::text, 'digital'::character varying::text])", name: "products_kind_check"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'inactive'::character varying::text, 'draft'::character varying::text])", name: "products_status_check"
    t.check_constraint "stock_quantity IS NULL OR stock_quantity >= 0", name: "products_stock_quantity_non_negative"
  end

  create_table "reporting_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name"
    t.float "value"
    t.uuid "inbox_id"
    t.uuid "user_id"
    t.uuid "conversation_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.float "value_in_business_hours"
    t.datetime "event_start_time", precision: nil
    t.datetime "event_end_time", precision: nil
    t.index ["conversation_id"], name: "index_reporting_events_on_conversation_id"
    t.index ["created_at"], name: "index_reporting_events_on_created_at"
    t.index ["inbox_id"], name: "index_reporting_events_on_inbox_id"
    t.index ["name"], name: "index_reporting_events_on_name"
    t.index ["user_id"], name: "index_reporting_events_on_user_id"
  end

  create_table "role_permissions_actions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "role_id", null: false
    t.string "permission_key", limit: 100, null: false
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.index ["permission_key"], name: "index_role_permissions_actions_on_permission_key"
    t.index ["role_id", "permission_key"], name: "index_role_perms_actions_unique", unique: true
    t.index ["role_id"], name: "index_role_permissions_actions_on_role_id"
  end

  create_table "roles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "key", null: false
    t.string "name", null: false
    t.text "description"
    t.string "type", limit: 10, default: "user", null: false
    t.boolean "system", default: false, null: false
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.index ["key"], name: "index_roles_on_key", unique: true
    t.index ["name"], name: "index_roles_on_name", unique: true
    t.index ["type", "name"], name: "index_roles_on_type_and_name", unique: true
    t.index ["type"], name: "index_roles_on_type"
  end

  create_table "runtime_configs", force: :cascade do |t|
    t.string "key", null: false
    t.text "value", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_runtime_configs_on_key", unique: true
  end

  create_table "scheduled_action_execution_logs", force: :cascade do |t|
    t.bigint "scheduled_action_id", null: false
    t.string "status", limit: 50, default: "completed", null: false
    t.text "result_message"
    t.jsonb "error_details", default: {}
    t.integer "retry_count", default: 0
    t.integer "execution_time_ms"
    t.text "execution_log"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_scheduled_action_execution_logs_on_created_at"
    t.index ["scheduled_action_id", "created_at"], name: "idx_exec_logs_action_created"
    t.index ["scheduled_action_id"], name: "index_scheduled_action_execution_logs_on_scheduled_action_id"
    t.index ["status"], name: "index_scheduled_action_execution_logs_on_status"
  end

  create_table "scheduled_action_notifications", force: :cascade do |t|
    t.bigint "scheduled_action_id", null: false
    t.uuid "user_id", null: false
    t.string "notification_type", limit: 20, null: false
    t.string "status", limit: 20, default: "pending", null: false
    t.text "message"
    t.text "error_details"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["notification_type"], name: "index_scheduled_action_notifications_on_notification_type"
    t.index ["scheduled_action_id", "notification_type"], name: "idx_notifications_action_type"
    t.index ["scheduled_action_id"], name: "index_scheduled_action_notifications_on_scheduled_action_id"
    t.index ["status"], name: "index_scheduled_action_notifications_on_status"
    t.index ["user_id", "created_at"], name: "idx_notifications_user_date"
    t.index ["user_id"], name: "index_scheduled_action_notifications_on_user_id"
  end

  create_table "scheduled_action_templates", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.string "action_type", limit: 50, null: false
    t.integer "default_delay_minutes"
    t.jsonb "payload", default: {}, null: false
    t.boolean "is_default", default: false
    t.boolean "is_public", default: false
    t.uuid "created_by", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["action_type"], name: "index_scheduled_action_templates_on_action_type"
    t.index ["is_default"], name: "idx_templates_default"
    t.index ["is_public"], name: "idx_templates_public"
  end

  create_table "scheduled_actions", force: :cascade do |t|
    t.uuid "contact_id"
    t.uuid "conversation_id"
    t.string "action_type", limit: 50, null: false
    t.string "status", limit: 20, default: "scheduled", null: false
    t.datetime "scheduled_for", null: false
    t.datetime "executed_at"
    t.jsonb "payload", default: {}, null: false
    t.bigint "template_id"
    t.uuid "created_by", null: false
    t.integer "retry_count", default: 0
    t.integer "max_retries", default: 3
    t.text "error_message"
    t.string "recurrence_type", limit: 20
    t.jsonb "recurrence_config", default: {}
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "notify_user_id"
    t.datetime "notification_sent_at"
    t.bigint "legacy_deal_id"
    t.uuid "deal_id"
    t.index ["action_type"], name: "index_scheduled_actions_on_action_type"
    t.index ["contact_id", "status"], name: "idx_scheduled_actions_contact_status"
    t.index ["contact_id"], name: "index_scheduled_actions_on_contact_id"
    t.index ["conversation_id"], name: "index_scheduled_actions_on_conversation_id"
    t.index ["deal_id", "status"], name: "idx_scheduled_actions_deal_status"
    t.index ["deal_id"], name: "index_scheduled_actions_on_deal_id"
    t.index ["legacy_deal_id"], name: "index_scheduled_actions_on_legacy_deal_id"
    t.index ["notify_user_id"], name: "index_scheduled_actions_on_notify_user_id"
    t.index ["scheduled_for"], name: "index_scheduled_actions_on_scheduled_for"
    t.index ["status", "scheduled_for"], name: "idx_scheduled_actions_status_time"
    t.index ["status"], name: "index_scheduled_actions_on_status"
  end

  create_table "setup_survey_responses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "team_size"
    t.string "daily_volume"
    t.string "main_channel"
    t.string "main_channel_other"
    t.string "uses_ai"
    t.string "biggest_pain"
    t.string "crm_experience"
    t.string "main_goal"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "onboarding_pushed_at"
    t.index ["user_id"], name: "index_setup_survey_responses_on_user_id", unique: true
  end

  create_table "social_selling_comment_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "comment_id", null: false
    t.string "igsid", null: false
    t.string "username"
    t.string "media_id"
    t.string "ad_id"
    t.string "parent_id"
    t.text "text"
    t.datetime "commented_at"
    t.string "status", default: "recebido", null: false
    t.string "reason"
    t.text "private_reply_text"
    t.string "private_reply_message_id"
    t.datetime "private_reply_at"
    t.string "public_reply_state"
    t.string "public_reply_text"
    t.uuid "conversation_id"
    t.datetime "started_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["inbox_id", "comment_id"], name: "index_social_selling_comment_events_on_inbox_id_and_comment_id", unique: true
    t.index ["inbox_id", "igsid"], name: "index_social_selling_comment_events_on_inbox_id_and_igsid"
  end

  create_table "social_selling_direct_threads", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "username", null: false
    t.string "full_name"
    t.string "thread_key"
    t.string "folder"
    t.datetime "last_activity_at"
    t.datetime "seen_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["inbox_id", "username"], name: "index_social_selling_direct_threads_on_inbox_id_and_username", unique: true
  end

  create_table "social_selling_prospects", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "username", null: false
    t.string "display_name"
    t.string "origin", default: "novo_seguidor", null: false
    t.string "status", default: "pendente_triagem", null: false
    t.string "decision"
    t.string "decision_reason"
    t.boolean "force_approach", default: false, null: false
    t.jsonb "dossier"
    t.text "profile_notes"
    t.text "opening_message"
    t.uuid "contact_id"
    t.uuid "conversation_id"
    t.uuid "last_message_id"
    t.integer "followups_sent", default: 0, null: false
    t.datetime "approached_at"
    t.datetime "last_outgoing_at"
    t.datetime "last_incoming_at"
    t.datetime "outcome_checked_at"
    t.string "outcome"
    t.string "pipeline_stage"
    t.uuid "pipeline_item_id"
    t.string "error_code"
    t.jsonb "events", default: [], null: false
    t.uuid "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "opening_channel"
    t.boolean "opening_uncertain", default: false, null: false
    t.datetime "opening_injected_at"
    t.string "browser_thread_id"
    t.boolean "is_private"
    t.datetime "followed_at"
    t.datetime "lost_at"
    t.string "lost_reason"
    t.index ["conversation_id"], name: "index_social_selling_prospects_on_conversation_id"
    t.index ["inbox_id", "lost_at"], name: "index_social_selling_prospects_on_inbox_id_and_lost_at"
    t.index ["inbox_id", "origin"], name: "index_social_selling_prospects_on_inbox_id_and_origin"
    t.index ["inbox_id", "status"], name: "index_social_selling_prospects_on_inbox_id_and_status"
    t.index ["inbox_id", "username"], name: "index_social_selling_prospects_on_inbox_id_and_username", unique: true
  end

  create_table "social_selling_settings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.boolean "enabled", default: false, null: false
    t.string "paused_reason"
    t.jsonb "config", default: {}, null: false
    t.jsonb "state", default: {}, null: false
    t.datetime "next_send_at"
    t.datetime "last_run_at"
    t.jsonb "last_run_result"
    t.datetime "running_until"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["inbox_id"], name: "index_social_selling_settings_on_inbox_id", unique: true
  end

  create_table "stage_inactivity_executions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "pipeline_stage_id", null: false
    t.string "rule_id", null: false
    t.string "base"
    t.string "action"
    t.datetime "executed_at", null: false
    t.jsonb "action_config", default: {}
    t.text "message_sent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["executed_at"], name: "index_stage_inactivity_executions_on_executed_at"
    t.index ["pipeline_item_id", "rule_id"], name: "index_stage_inactivity_on_item_and_rule", unique: true
    t.index ["pipeline_item_id"], name: "index_stage_inactivity_executions_on_pipeline_item_id"
  end

  create_table "stage_movements", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "pipeline_item_id", null: false
    t.uuid "from_stage_id"
    t.uuid "to_stage_id", null: false
    t.uuid "moved_by_id"
    t.integer "movement_type", default: 0
    t.text "notes"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["pipeline_item_id"], name: "index_stage_movements_on_pipeline_item_id"
    t.index ["to_stage_id", "created_at"], name: "index_stage_movements_on_to_stage_id_and_created_at"
  end

  create_table "taggings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "tag_id"
    t.string "taggable_type"
    t.uuid "taggable_id"
    t.string "tagger_type"
    t.uuid "tagger_id"
    t.string "context", limit: 128
    t.datetime "created_at", precision: nil
    t.index ["context"], name: "index_taggings_on_context"
    t.index ["tag_id", "taggable_id", "taggable_type", "context", "tagger_id", "tagger_type"], name: "taggings_idx", unique: true
    t.index ["tag_id"], name: "index_taggings_on_tag_id"
    t.index ["taggable_id", "taggable_type", "context"], name: "index_taggings_on_taggable_id_and_taggable_type_and_context"
    t.index ["taggable_id", "taggable_type", "tagger_id", "context"], name: "taggings_idy"
    t.index ["taggable_id"], name: "index_taggings_on_taggable_id"
    t.index ["taggable_type"], name: "index_taggings_on_taggable_type"
    t.index ["tagger_id", "tagger_type"], name: "index_taggings_on_tagger_id_and_tagger_type"
    t.index ["tagger_id"], name: "index_taggings_on_tagger_id"
  end

  create_table "tags", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name"
    t.integer "taggings_count", default: 0
    t.index ["name"], name: "index_tags_on_name", unique: true
  end

  create_table "team_members", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "team_id", null: false
    t.uuid "user_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["team_id", "user_id"], name: "index_team_members_on_team_id_and_user_id", unique: true
    t.index ["team_id"], name: "index_team_members_on_team_id"
    t.index ["user_id"], name: "index_team_members_on_user_id"
  end

  create_table "teams", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.boolean "allow_auto_assign", default: true
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["name"], name: "index_teams_on_name", unique: true
  end

  create_table "telegram_bots", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name"
    t.string "auth_key"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "user_roles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "role_id", null: false
    t.uuid "granted_by_id"
    t.datetime "granted_at", default: -> { "CURRENT_TIMESTAMP" }
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.index ["granted_at"], name: "index_user_roles_on_granted_at"
    t.index ["granted_by_id"], name: "index_user_roles_on_granted_by_id"
    t.index ["role_id"], name: "index_user_roles_on_role_id"
    t.index ["user_id", "role_id"], name: "index_user_roles_unique", unique: true
    t.index ["user_id"], name: "index_user_roles_on_user_id"
  end

  create_table "user_tours", force: :cascade do |t|
    t.uuid "user_id", null: false
    t.string "tour_key", null: false
    t.string "status", default: "completed", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "tour_key"], name: "index_user_tours_on_user_id_and_tour_key", unique: true
    t.index ["user_id"], name: "index_user_tours_on_user_id"
  end

  create_table "users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "provider", default: "email", null: false
    t.string "uid", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.integer "sign_in_count", default: 0, null: false
    t.datetime "current_sign_in_at"
    t.datetime "last_sign_in_at"
    t.string "current_sign_in_ip"
    t.string "last_sign_in_ip"
    t.string "confirmation_token"
    t.datetime "confirmed_at"
    t.datetime "confirmation_sent_at"
    t.string "unconfirmed_email"
    t.string "name", null: false
    t.string "display_name"
    t.string "email"
    t.json "tokens"
    t.string "pubsub_token"
    t.integer "availability", default: 0
    t.jsonb "ui_settings", default: {}
    t.jsonb "custom_attributes", default: {}
    t.string "type"
    t.text "message_signature"
    t.string "otp_secret"
    t.boolean "otp_required_for_login", default: false, null: false
    t.integer "consumed_timestep"
    t.text "otp_backup_codes", default: [], array: true
    t.integer "mfa_method", default: 0, null: false
    t.string "email_otp_secret"
    t.datetime "email_otp_sent_at"
    t.integer "email_otp_attempts", default: 0
    t.datetime "mfa_confirmed_at"
    t.datetime "last_mfa_failure_at"
    t.integer "failed_mfa_attempts", default: 0
    t.datetime "created_at", default: -> { "now()" }, null: false
    t.datetime "updated_at", default: -> { "now()" }, null: false
    t.index ["email"], name: "index_users_on_email"
    t.index ["email_otp_sent_at"], name: "index_users_on_email_otp_sent_at"
    t.index ["mfa_method"], name: "index_users_on_mfa_method"
    t.index ["otp_required_for_login"], name: "index_users_on_otp_required_for_login"
    t.index ["pubsub_token"], name: "index_users_on_pubsub_token", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["uid", "provider"], name: "index_users_on_uid_and_provider", unique: true
  end

  create_table "vetorial_agent_audits", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.string "action", null: false
    t.string "idempotency_key", null: false
    t.uuid "actor_id"
    t.string "request_sha256", null: false
    t.jsonb "response", default: {}, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deployment_id", "action", "idempotency_key"], name: "vetorial_audit_idempotency", unique: true
    t.index ["deployment_id"], name: "index_vetorial_agent_audits_on_deployment_id"
  end

  create_table "vetorial_agent_commands", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.string "key", null: false
    t.string "kind", null: false
    t.string "status", default: "pending", null: false
    t.jsonb "payload", default: {}, null: false
    t.jsonb "result", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_vetorial_agent_commands_on_conversation_id"
    t.index ["key"], name: "index_vetorial_agent_commands_on_key", unique: true
  end

  create_table "vetorial_agent_deployments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "agent_bot_id", null: false
    t.string "slug", null: false
    t.uuid "active_revision_id"
    t.integer "policy_epoch", default: 1, null: false
    t.integer "lock_version", default: 0, null: false
    t.string "control_source", default: "legacy_transition", null: false
    t.boolean "guard_ready", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_bot_id"], name: "index_vetorial_agent_deployments_on_agent_bot_id", unique: true
    t.index ["slug"], name: "index_vetorial_agent_deployments_on_slug", unique: true
    t.check_constraint "policy_epoch > 0 AND lock_version >= 0 AND (control_source::text = ANY (ARRAY['crm'::character varying::text, 'legacy_transition'::character varying::text]))", name: "vetorial_deployment_contract"
  end

  create_table "vetorial_agent_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.jsonb "payload", default: {}, null: false
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_vetorial_agent_events_on_conversation_id"
    t.index ["created_at"], name: "vetorial_events_pending", where: "(delivered_at IS NULL)"
  end

  create_table "vetorial_agent_executions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.uuid "execution_id", null: false
    t.uuid "conversation_id", null: false
    t.string "role", null: false
    t.string "source", null: false
    t.integer "revision", null: false
    t.integer "policy_epoch", null: false
    t.string "status", null: false
    t.bigint "latency_ms", null: false
    t.string "outcome", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deployment_id", "execution_id"], name: "vetorial_execution_identity", unique: true
    t.index ["deployment_id", "source", "occurred_at"], name: "vetorial_execution_metrics"
    t.index ["deployment_id"], name: "index_vetorial_agent_executions_on_deployment_id"
  end

  create_table "vetorial_agent_known_contacts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.string "phone_key", null: false
    t.datetime "created_at", null: false
    t.index ["deployment_id", "phone_key"], name: "vetorial_known_contact_phone", unique: true
  end

  create_table "vetorial_agent_profiles", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.string "role", null: false
    t.string "name", null: false
    t.string "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deployment_id", "role"], name: "index_vetorial_agent_profiles_on_deployment_id_and_role", unique: true
    t.index ["deployment_id"], name: "index_vetorial_agent_profiles_on_deployment_id"
    t.check_constraint "role::text = ANY (ARRAY['atendimento'::character varying::text, 'analista'::character varying::text])", name: "vetorial_profile_role"
  end

  create_table "vetorial_agent_revisions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.integer "number", null: false
    t.jsonb "payload", null: false
    t.string "sha256", null: false
    t.string "status", default: "draft", null: false
    t.uuid "created_by_id"
    t.uuid "restored_from_id"
    t.datetime "published_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deployment_id", "id"], name: "vetorial_revision_owner", unique: true
    t.index ["deployment_id", "number"], name: "index_vetorial_agent_revisions_on_deployment_id_and_number", unique: true
    t.index ["deployment_id"], name: "index_vetorial_agent_revisions_on_deployment_id"
    t.check_constraint "number > 0 AND (status::text = ANY (ARRAY['draft'::character varying::text, 'published'::character varying::text])) AND sha256::text ~ '^[0-9a-f]{64}$'::text AND jsonb_typeof(payload) = 'object'::text", name: "vetorial_revision_contract"
  end

  create_table "vetorial_agent_runtime_statuses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.string "instance_id", null: false
    t.uuid "applied_revision_id"
    t.string "sha256"
    t.datetime "heartbeat_at"
    t.jsonb "integrations", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "revision"
    t.integer "policy_epoch"
    t.index ["deployment_id", "instance_id"], name: "vetorial_runtime_instance", unique: true
    t.index ["deployment_id"], name: "index_vetorial_agent_runtime_statuses_on_deployment_id"
  end

  create_table "vetorial_agent_states", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "conversation_id", null: false
    t.bigint "version", default: 0, null: false
    t.boolean "paused", default: false, null: false
    t.string "reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "fields", default: {}, null: false
    t.jsonb "field_values", default: {}, null: false
    t.index ["conversation_id"], name: "index_vetorial_agent_states_on_conversation_id", unique: true
  end

  create_table "vetorial_agent_telemetry_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.uuid "event_id", null: false
    t.string "kind", null: false
    t.string "payload_sha256", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deployment_id"], name: "index_vetorial_agent_telemetry_events_on_deployment_id"
    t.index ["event_id"], name: "index_vetorial_agent_telemetry_events_on_event_id", unique: true
  end

  create_table "vetorial_agent_test_sessions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "profile_id", null: false
    t.uuid "owner_id", null: false
    t.uuid "revision_id", null: false
    t.string "idempotency_key", null: false
    t.string "input_sha256", null: false
    t.string "sha256", null: false
    t.jsonb "plan", default: {}, null: false
    t.jsonb "messages", default: [], null: false
    t.string "state", default: "pending", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id"], name: "index_vetorial_agent_test_sessions_on_owner_id"
    t.index ["profile_id", "owner_id", "idempotency_key"], name: "vetorial_test_creation_key", unique: true
    t.index ["profile_id"], name: "index_vetorial_agent_test_sessions_on_profile_id"
    t.index ["revision_id"], name: "index_vetorial_agent_test_sessions_on_revision_id"
  end

  create_table "vetorial_agent_usages", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "deployment_id", null: false
    t.uuid "call_id", null: false
    t.uuid "execution_id", null: false
    t.string "source", null: false
    t.string "provider", null: false
    t.string "model", null: false
    t.bigint "input_tokens", null: false
    t.bigint "cached_tokens", null: false
    t.bigint "output_tokens", null: false
    t.bigint "reasoning_tokens", null: false
    t.bigint "cost_micro_usd"
    t.string "usage_state", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "pricing_version"
    t.index ["deployment_id", "call_id"], name: "vetorial_usage_identity", unique: true
    t.index ["deployment_id", "source", "occurred_at"], name: "vetorial_usage_metrics"
    t.index ["deployment_id"], name: "index_vetorial_agent_usages_on_deployment_id"
  end

  create_table "webhooks", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id"
    t.string "url"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "webhook_type", default: 0
    t.jsonb "subscriptions", default: ["conversation_status_changed", "conversation_updated", "conversation_created", "contact_created", "contact_updated", "message_created", "message_updated", "webwidget_triggered"]
    t.string "name"
    t.index ["url"], name: "index_webhooks_on_url", unique: true
  end

  create_table "whatsapp_tracking_deliveries", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "event_id", limit: 64, null: false
    t.string "dataset_id", limit: 30, null: false
    t.string "credential_ref", limit: 120, null: false
    t.jsonb "event", null: false
    t.string "status", default: "pending", null: false
    t.integer "attempt_count", default: 0, null: false
    t.datetime "available_at", null: false
    t.datetime "claimed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "mode", default: "production", null: false
    t.datetime "expires_at", null: false
    t.uuid "consent_visitor_id"
    t.uuid "rule_id"
    t.string "rule_name", limit: 120
    t.string "rule_trigger", limit: 30
    t.uuid "stage_id"
    t.index ["claimed_at"], name: "idx_whatsapp_tracking_delivery_claimed", where: "((status)::text = 'sending'::text)"
    t.index ["consent_visitor_id"], name: "index_whatsapp_tracking_deliveries_on_consent_visitor_id"
    t.index ["inbox_id", "event_id", "dataset_id", "mode"], name: "idx_whatsapp_tracking_delivery_identity", unique: true
    t.index ["inbox_id", "event_id", "mode"], name: "idx_whatsapp_tracking_qualified_contact", unique: true, where: "((event ->> 'event_name'::text) = 'QualifiedLead'::text)"
    t.index ["status", "available_at"], name: "idx_whatsapp_tracking_delivery_ready"
  end

  create_table "whatsapp_tracking_destinations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "name", limit: 120, null: false
    t.string "dataset_id", limit: 30, null: false
    t.string "credential_ref", limit: 120, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["inbox_id", "dataset_id"], name: "idx_whatsapp_tracking_destination_dataset", unique: true
    t.index ["inbox_id"], name: "index_whatsapp_tracking_destinations_on_inbox_id"
  end

  create_table "whatsapp_tracking_receipts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "delivery_id", null: false
    t.integer "attempt_number", null: false
    t.string "status", null: false
    t.integer "http_status"
    t.integer "error_code"
    t.integer "error_subcode"
    t.datetime "created_at", null: false
    t.index ["delivery_id", "attempt_number"], name: "idx_whatsapp_tracking_receipt_attempt", unique: true
  end

  create_table "whatsapp_tracking_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id", null: false
    t.string "name", limit: 120, null: false
    t.jsonb "draft", default: {}, null: false
    t.jsonb "published"
    t.boolean "active", default: false, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["inbox_id"], name: "idx_whatsapp_tracking_active_rules", where: "active"
    t.index ["inbox_id"], name: "index_whatsapp_tracking_rules_on_inbox_id"
  end

  create_table "working_hours", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "inbox_id"
    t.integer "day_of_week", null: false
    t.boolean "closed_all_day", default: false
    t.integer "open_hour"
    t.integer "open_minutes"
    t.integer "close_hour"
    t.integer "close_minutes"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "open_all_day", default: false
    t.index ["inbox_id"], name: "index_working_hours_on_inbox_id"
  end

  add_foreign_key "access_tokens", "users", column: "issued_id"
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "agent_bot_inboxes", "agent_bots", column: "facebook_comment_agent_bot_id", on_delete: :nullify
  add_foreign_key "ai_agent_products", "products", on_delete: :cascade
  add_foreign_key "automation_rule_runs", "automation_rules", on_delete: :cascade
  add_foreign_key "automation_sessions", "automations", on_delete: :cascade
  add_foreign_key "automation_sessions", "conversations", on_delete: :cascade
  add_foreign_key "automation_sessions", "messages", column: "entry_message_id", on_delete: :nullify
  add_foreign_key "automations", "inboxes", on_delete: :cascade
  add_foreign_key "contact_companies", "contacts"
  add_foreign_key "contact_companies", "contacts", column: "company_id"
  add_foreign_key "cra_qualification_sessions", "conversations", on_delete: :cascade
  add_foreign_key "cra_qualification_sessions", "messages", column: "entry_message_id", on_delete: :nullify
  add_foreign_key "cra_tracking_ad_matches", "cra_tracking_ads", column: "ad_id"
  add_foreign_key "cra_tracking_ad_matches", "lead_acquisition_scope_events", column: "scope_event_id", on_delete: :cascade
  add_foreign_key "cra_tracking_candidates", "messages", on_delete: :cascade
  add_foreign_key "cra_tracking_site_events", "cra_tracking_site_visitors", column: "visitor_id", on_delete: :cascade
  add_foreign_key "crm_forms", "pipeline_stages", column: "default_stage_id"
  add_foreign_key "crm_forms", "pipelines", column: "default_pipeline_id"
  add_foreign_key "data_privacy_consents", "users"
  add_foreign_key "deal_contacts", "contacts"
  add_foreign_key "deal_contacts", "pipeline_items"
  add_foreign_key "deal_conversations", "conversations"
  add_foreign_key "deal_conversations", "pipeline_items"
  add_foreign_key "deal_history_events", "users", column: "actor_id"
  add_foreign_key "facebook_comment_moderations", "conversations"
  add_foreign_key "facebook_comment_moderations", "messages"
  add_foreign_key "instagram_amh_deliveries", "instagram_amh_inbound_events", column: "confirmation_event_id"
  add_foreign_key "instagram_amh_deliveries", "instagram_amh_inbound_events", column: "inbound_event_id"
  add_foreign_key "instagram_amh_deliveries", "instagram_amh_visual_proofs", column: "proof_id"
  add_foreign_key "instagram_amh_inbound_events", "inboxes"
  add_foreign_key "macro_executions", "conversations"
  add_foreign_key "macro_executions", "macros"
  add_foreign_key "macro_executions", "users"
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "pipeline_item_products", "pipeline_items", on_delete: :cascade
  add_foreign_key "pipeline_item_products", "product_variants", on_delete: :restrict
  add_foreign_key "pipeline_item_products", "products", on_delete: :restrict
  add_foreign_key "pipeline_items", "contacts"
  add_foreign_key "pipeline_items", "contacts", column: "company_id"
  add_foreign_key "pipeline_items", "contacts", column: "primary_contact_id"
  add_foreign_key "pipeline_items", "conversations"
  add_foreign_key "pipeline_items", "pipeline_stages"
  add_foreign_key "pipeline_items", "pipelines"
  add_foreign_key "pipeline_items", "users", column: "closed_by_id", on_delete: :nullify
  add_foreign_key "pipeline_items", "users", column: "owner_id"
  add_foreign_key "pipeline_service_definitions", "pipelines"
  add_foreign_key "pipeline_tasks", "pipeline_items"
  add_foreign_key "pipeline_tasks", "pipeline_tasks", column: "parent_task_id"
  add_foreign_key "pipeline_whatsapp_inboxes", "inboxes", on_delete: :cascade
  add_foreign_key "pipeline_whatsapp_inboxes", "pipelines", on_delete: :cascade
  add_foreign_key "product_variants", "products", on_delete: :cascade
  add_foreign_key "role_permissions_actions", "roles"
  add_foreign_key "scheduled_action_execution_logs", "scheduled_actions"
  add_foreign_key "scheduled_action_notifications", "scheduled_actions", on_delete: :cascade
  add_foreign_key "scheduled_actions", "contacts", on_delete: :cascade
  add_foreign_key "scheduled_actions", "conversations", on_delete: :cascade
  add_foreign_key "scheduled_actions", "pipeline_items", column: "deal_id"
  add_foreign_key "setup_survey_responses", "users"
  add_foreign_key "stage_inactivity_executions", "pipeline_items", on_delete: :cascade
  add_foreign_key "stage_movements", "pipeline_items"
  add_foreign_key "stage_movements", "pipeline_stages", column: "from_stage_id"
  add_foreign_key "stage_movements", "pipeline_stages", column: "to_stage_id"
  add_foreign_key "user_roles", "roles"
  add_foreign_key "user_roles", "users"
  add_foreign_key "user_roles", "users", column: "granted_by_id"
  add_foreign_key "vetorial_agent_audits", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_commands", "conversations"
  add_foreign_key "vetorial_agent_deployments", "agent_bots"
  add_foreign_key "vetorial_agent_deployments", "vetorial_agent_revisions", column: "active_revision_id"
  add_foreign_key "vetorial_agent_deployments", "vetorial_agent_revisions", column: ["id", "active_revision_id"], primary_key: ["deployment_id", "id"], name: "vetorial_active_revision_owner"
  add_foreign_key "vetorial_agent_events", "conversations"
  add_foreign_key "vetorial_agent_executions", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_known_contacts", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_profiles", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_revisions", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_runtime_statuses", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_states", "conversations"
  add_foreign_key "vetorial_agent_telemetry_events", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "vetorial_agent_test_sessions", "users", column: "owner_id"
  add_foreign_key "vetorial_agent_test_sessions", "vetorial_agent_profiles", column: "profile_id"
  add_foreign_key "vetorial_agent_test_sessions", "vetorial_agent_revisions", column: "revision_id"
  add_foreign_key "vetorial_agent_usages", "vetorial_agent_deployments", column: "deployment_id"
  add_foreign_key "whatsapp_tracking_deliveries", "cra_tracking_site_visitors", column: "consent_visitor_id"
  add_foreign_key "whatsapp_tracking_deliveries", "inboxes", on_delete: :cascade
  add_foreign_key "whatsapp_tracking_destinations", "inboxes", on_delete: :cascade
  add_foreign_key "whatsapp_tracking_receipts", "whatsapp_tracking_deliveries", column: "delivery_id", on_delete: :cascade
  add_foreign_key "whatsapp_tracking_rules", "inboxes", on_delete: :cascade
end
