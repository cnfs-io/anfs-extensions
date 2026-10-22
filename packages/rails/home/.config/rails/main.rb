# frozen_string_literal: true

# Source the lib.rb functions
require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/lib")
validate_context

def selected_templates = @selected_templates ||= get_selected_templates

# rubocop:disable Naming/AccessorMethodName
def get_selected_templates
  # If strict? then return all templates that are defined in the config file; a template set to
  # false (a recipe's `ui: false`) is left out
  return templates_map.keys.intersection(enabled_templates) if config_x.strict?

  # If not strict? then prompt the user for each template
  # The default refelcts the presence of the key in config_values
  templates_map.keys.each_with_object([]) do |name, ary|
    ary.append(name) if yes_with_default?("Apply Template '#{name}'?", enabled_templates.include?(name))
  end
end
# rubocop:enable Naming/AccessorMethodName

def enabled_templates = config_x.templates.reject { |_name, value| value == false }.keys

# Determine if processing should continue
say("No template files found", :yellow) && return if templates_map.empty?

if config_x.strict? && enabled_templates.empty?
  say("No templates defined in config when in strict mode", :yellow)
  return
end

# Select/process templates
if selected_templates.empty?
  say("No templates available/selected", :yellow)
else
  selected_templates.each { |name| apply(templates_map[name].to_s) }
  templates.each_value(&:apply)
end
