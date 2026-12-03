#!/usr/bin/env bash
set -euo pipefail

cd /opt/faberi-inbox

docker compose exec -T rails bundle exec rails runner - <<'RUBY'
keys = %w[INSTALLATION_NAME BRAND_NAME LOGO LOGO_DARK LOGO_THUMBNAIL BRAND_URL WIDGET_BRAND_URL DISPLAY_MANIFEST]
defaults = ConfigLoader.new.general_configs.index_by { |config| config.fetch('name') }
abort 'A imagem do Faberi Inbox precisa estar em execução.' unless defaults.fetch('BRAND_NAME').fetch('value') == 'Faberi'

InstallationConfig.transaction do
  keys.each do |key|
    config = InstallationConfig.find_or_initialize_by(name: key)
    config.value = defaults.fetch(key).fetch('value')
    config.save!
  end
end

puts 'Marca Faberi aplicada.'
RUBY
