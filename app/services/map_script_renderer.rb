require 'json'
require 'open3'

class MapScriptRenderer
  class Error < StandardError; end

  Result = Struct.new(:body, :content_type)
  OWS_PARAMETERS = %w[REQUEST VERSION TRANSPARENT TRANSPARENCY SERVICE SRS CRS WIDTH HEIGHT BBOX FORMAT LAYERS].freeze

  def self.parameters(params)
    params.each_pair.each_with_object({}) do |(name, value), normalized|
      key = name.upcase
      normalized[key] = value if OWS_PARAMETERS.include?(key) && value.is_a?(String)
    end
  end

  def self.render(parameters:, online_resource:, rasters:)
    input = { parameters: parameters, online_resource: online_resource, rasters: rasters }
    python = ENV.fetch('MAPSCRIPT_PYTHON', 'python3')
    script = Rails.root.join('lib/mapserver/render.py').to_s
    output, diagnostics, status = Open3.capture3(python, script, stdin_data: JSON.generate(input), binmode: true)

    unless status.success?
      raise Error, "Python MapScript failed (#{status}): #{diagnostics.strip}"
    end

    header, separator, body = output.partition("\n")
    unless separator == "\n" && !body.empty? && !header.empty? && !header.match?(/[\r\0]/)
      raise Error, 'Python MapScript returned an invalid response'
    end

    Result.new(body, header)
  rescue Errno::ENOENT => error
    raise Error, "Could not start Python MapScript: #{error.message}"
  end
end
