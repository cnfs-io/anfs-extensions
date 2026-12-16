# rails

post_install() {
  source <(mise activate bash)
  install_gem \
    brakeman bundler-audit \
    foreman pg rails \
    factory_bot_rails \
    pry-rails \
    rubocop-rails rubocop-minitest \
    ruby-lsp-rails \
    tailwindcss-rails
}
