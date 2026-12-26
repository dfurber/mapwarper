require 'test_helper'
require 'open3'
require 'tempfile'

class MapRenderingTest < ActionDispatch::IntegrationTest
  WEST = [50, 100, 200].freeze
  EAST = [200, 50, 100].freeze
  ORIGINAL = [100, 200, 50].freeze
  GET_MAP = {
    'SERVICE' => 'WMS', 'VERSION' => '1.1.1', 'REQUEST' => 'GetMap',
    'BBOX' => '-2,-2,2,2', 'SRS' => 'EPSG:4326', 'WIDTH' => '256',
    'HEIGHT' => '256', 'FORMAT' => 'image/png', 'TRANSPARENT' => 'TRUE'
  }.freeze

  setup do
    @created_files = []
    @map = Map.create!(title: 'West sheet')
    east_map = Map.create!(title: 'East sheet')
    @map.update_columns(filename: "renderer-original-#{@map.id}.tif")
    @map.update!(status: :warped)
    east_map.update!(status: :warped)

    write_raster(@map.warped_filename, WEST, -2, 0)
    write_raster(east_map.warped_filename, EAST, 0, 2)
    write_raster(@map.unwarped_filename, ORIGINAL, -2, 0)
    @layer = Layer.create!(name: 'Public mosaic', is_visible: true)
    @layer.maps << [@map, east_map]
    @layer.update_counts
    run_gdal('gdaltindex', '-write_absolute_path', @layer.tileindex_path,
             @map.warped_filename, east_map.warped_filename)
    @created_files.concat(Dir[@layer.tileindex_path.sub(/\.shp\z/, '.*')])

    @private_layer = Layer.create!(name: 'Private mosaic', is_visible: false)
    @private_layer.maps << @map
    @private_layer.update_counts
  end

  teardown do
    FileUtils.rm_f(@created_files)
  end

  test 'map WMS, unwarped preview, and XYZ return the requested raster' do
    get "/maps/wms/#{@map.id}", GET_MAP.dup
    assert_png_pixel(WEST, 64)

    get "/maps/wms/#{@map.id}", GET_MAP.merge('STATUS' => 'unwarped')
    assert_png_pixel(ORIGINAL, 64)

    get "/maps/tile/#{@map.id}/8/127/127"
    assert_png_pixel(WEST, 128)

    get "/maps/tile/#{@map.id}", { z: 8, x: 127, y: 127 }
    assert_png_pixel(WEST, 128)
  end

  test 'mosaic WMS, XYZ, and layer aliases preserve both sheets' do
    ["/mosaics/wms/#{@layer.id}", "/layers/wms/#{@layer.id}", "/layers/#{@layer.id}/wms"].each do |url|
      get url, GET_MAP.dup
      assert_png_pixel(WEST, 64)
      assert_png_pixel(EAST, 192)
    end

    get "/mosaics/wms", GET_MAP.merge("id" => @layer.id)
    assert_png_pixel(EAST, 192)

    ["/mosaics/tile/#{@layer.id}", "/layers/tile/#{@layer.id}"].each do |url|
      get "#{url}/8/128/127"
      assert_png_pixel(EAST, 128)

      get url, { z: 8, x: 128, y: 127 }
      assert_png_pixel(EAST, 128)
    end
  end

  test 'multi-mosaic WMS advertises and serves public mosaics only' do
    url = "/layers/#{@layer.id}/wms2"
    get url, GET_MAP.merge('REQUEST' => 'GetCapabilities')
    assert_response :success
    assert_includes response.body, "<Name>layer_#{@layer.id}</Name>"
    refute_includes response.body, "<Name>layer_#{@private_layer.id}</Name>"

    get url, GET_MAP.merge('LAYERS' => "layer_#{@layer.id}")
    assert_png_pixel(WEST, 64)
    assert_png_pixel(EAST, 192)

    get url, GET_MAP.merge('LAYERS' => "layer_#{@private_layer.id}")
    assert_match(/ServiceException/, response.body)
  end

  private

  def write_raster(path, rgb, west, east)
    @created_files << path
    Tempfile.create(['mapwarper-test', '.ppm']) do |input|
      input.binmode
      input.write("P6\n32 32\n255\n")
      input.write(rgb.pack('C*') * (32 * 32))
      input.flush
      command = ['gdal_translate', '-q', '-of', 'GTiff', '-a_srs', 'EPSG:4326',
                 '-a_ullr', west.to_s, '2', east.to_s, '-2', input.path, path]
      run_gdal(*command)
    end
  end

  def assert_png_pixel(rgb, x)
    assert_response :success
    assert_equal 'image/png', response.content_type
    assert response.body.b.start_with?("\x89PNG\r\n\x1a\n".b)

    Tempfile.create(['mapwarper-response', '.png']) do |image|
      image.binmode
      image.write(response.body)
      image.flush
      output = run_gdal('gdallocationinfo', '-valonly', '-b', '1', '-b', '2', '-b', '3',
                        image.path, x.to_s, '128')
      assert_equal rgb, output.lines.map { |value| Integer(value) }
    end
  end

  def run_gdal(*command)
    output, error, status = Open3.capture3(*command)
    assert status.success?, "#{command.first} failed: #{error}"
    output
  end
end
