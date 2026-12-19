require "test_helper"
require "tmpdir"
require "zip"

class MapBatchImporterTest < ActiveSupport::TestCase
  test "imports zip bundle with bundled photos, skips duplicates, and merges existing updates" do
    Dir.mktmpdir do |dir|
      zip_path = File.join(dir, "sample-bbq.zip")
      png_bytes = minimal_png

      batch = {
        "schema_version" => "1.0",
        "map" => {
          "slug" => "sf-test-bbq",
          "title" => "SF Test BBQ",
          "description" => "Smokehouse favorites",
          "basemap" => "voyager"
        },
        "new_spots" => [
          {
            "name" => "Breakwater BBQ",
            "address" => "10151 Cabrillo Hwy, El Granada, CA 94018, USA",
            "latitude" => 37.517638,
            "longitude" => -122.500177,
            "description" => "Coastal Texas-style brisket.",
            "recommended_item" => "Brisket, ribs",
            "hours" => "Thu-Sun 12:00-20:00",
            "color" => "coral",
            "icon" => "utensils",
            "photos" => [ "photos/0-breakwater.png" ]
          },
          {
            "name" => "Unverified Smokehouse",
            "address" => "Unknown",
            "latitude" => nil,
            "longitude" => nil
          },
          {
            "name" => "Traversal Attack Spot",
            "address" => "123 Market St, San Francisco, CA 94105",
            "latitude" => 37.793,
            "longitude" => -122.395,
            "photos" => [ "../../etc/passwd" ]
          }
        ],
        "existing_spot_updates" => [
          {
            "match_name" => "Breakwater BBQ",
            "recommended_item" => "Sausage",
            "reddit_user" => "u/pitmaster",
            "description_append" => "Must order: Sausage (u/pitmaster)."
          }
        ]
      }

      Zip::File.open(zip_path, create: true) do |zip|
        zip.get_output_stream("batch.json") { |f| f.write(JSON.generate(batch)) }
        zip.get_output_stream("photos/0-breakwater.png") { |f| f.write(png_bytes) }
      end

      dry = MapBatchImporter.import!(zip_path, dry_run: true)
      assert dry.dry_run
      assert dry.created_map
      assert_equal 2, dry.created_spots
      assert_equal 1, dry.skipped_spots
      assert_equal 1, dry.attached_photos
      assert_equal 1, dry.failed_photos
      assert_nil Map.find_by(slug: "sf-test-bbq")

      res = MapBatchImporter.import!(zip_path)
      assert res.created_map
      assert_equal "sf-test-bbq", res.map_slug
      assert_equal 2, res.created_spots
      assert_equal 1, res.skipped_spots
      assert_equal 1, res.attached_photos
      assert_equal 1, res.failed_photos
      assert_equal 1, res.updated_existing

      map = Map.find_by!(slug: "sf-test-bbq")
      assert_equal 2, map.markers.count
      breakwater = map.markers.find_by!(title: "Breakwater BBQ")
      assert_equal "10151 Cabrillo Hwy, El Granada, CA 94018", breakwater.address
      assert_equal "utensils", breakwater.icon
      assert_equal 1, breakwater.photos.count
      plain = breakwater.content.to_plain_text
      assert_includes plain, "Coastal Texas-style brisket."
      assert_includes plain, "Must order: Brisket, ribs"
      assert_includes plain, "Must order: Sausage (u/pitmaster)."

      # Re-running is idempotent
      res2 = MapBatchImporter.import!(zip_path)
      assert_not res2.created_map
      assert_equal 0, res2.created_spots
      assert_equal 3, res2.skipped_spots
      assert_equal 0, res2.updated_existing
      assert_equal 1, res2.skipped_existing
    end
  end

  private

  def minimal_png
    chunk = ->(type, data) { t = type.b; d = data.b; [ d.bytesize ].pack("N") + t + d + [ Zlib.crc32(t + d) ].pack("N") }
    ihdr = [ 2, 2, 8, 2, 0, 0, 0 ].pack("N2C5")
    raw = ("\x00".b + "\x00\x88\xff".b * 2) * 2
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", ihdr) + chunk.call("IDAT", Zlib::Deflate.deflate(raw)) + chunk.call("IEND", "")
  end
end
