# Be sure to restart your server when you modify this file.

# Configure sensitive parameters which will be filtered from the log file.
Rails.application.config.filter_parameters += [
  :password, :secret, :_key, :auth, :crypt, :salt, :certificate, :otp, :access, :private, :protected, :ssn,
  :api_hash, :admin_token, :instance_token
]

# Regex to filter all occurrences of 'token' in keys except for 'website_token'
filter_regex = /\A(?!.*\bwebsite_token\b).*token/i

# Apply the regex for filtering
Rails.application.config.filter_parameters += [filter_regex]

# Meta ingress contains private social data; keep it out of request logs.
Rails.application.config.filter_parameters += [:entry, :code, :state]
Rails.application.config.filter_parameters += [:event, :rate_key, :encrypted_payload]

Rails.application.config.filter_parameters += [:email_hash, :assertion, :attribution_id, :inbound_event_id]

# Evolution ingress includes the API key and private message bodies.
Rails.application.config.filter_parameters += [:apikey, :data]

# Lead intake and acquisition signals must not enter request logs.
Rails.application.config.filter_parameters += [:authorization, :contact, :page_url, :ctwa_clid, :ctwaClid, :lead_acquisition]

Rails.application.config.filter_parameters += [:phone_number, :visitor_id, :first_touch, :last_touch, :acquisition, :consent, :contact_consent, :headline, :source_url, :resolution]

Rails.application.config.filter_parameters += [:credential_ref, 'draft.text']

Rails.application.config.filter_parameters += [:client_ip_address, :client_user_agent]
