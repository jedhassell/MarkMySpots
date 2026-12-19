seed_images_dir = Rails.root.join("db/seed_images")

example = Map.find_or_initialize_by(slug: "example")
example.title = "San Francisco Weekend Guide"
example.description = "A curated weekend loop of viewpoints, bakeries, parks, and coffee spots. Try unlocking edit mode with the secret: demo-secret"
example.basemap = "voyager"
example.edit_secret = "demo-secret" if example.new_record?
example.in_sitemap = true if example.new_record?
example.save!

spots = [
  {
    title: "Tartine Bakery",
    address: "600 Guerrero St, Mission District, San Francisco, CA",
    latitude: 37.761418,
    longitude: -122.424104,
    color: "amber",
    icon: "coffee",
    images: %w[tartine_bakery.jpg tartine_pastries.jpg],
    html: <<~HTML
      <h1>Must-Order Pastries</h1>
      <div>Arrive around 8:30 AM before the morning line wraps around the corner.</div>
      <ul>
        <li><strong>Morning Bun</strong> — orange zest &amp; cardamom sugar</li>
        <li><strong>Country Loaf</strong> — warm out of the oven in the afternoon</li>
        <li><strong>Almond Croissant</strong> — flaky and rich</li>
      </ul>
      <blockquote>Grab pastries here and walk two blocks to Dolores Park for sunshine and skyline views.</blockquote>
    HTML
  },
  {
    title: "Golden Gate Overlook",
    address: "Langdon Ct, Presidio, San Francisco, CA",
    latitude: 37.801291,
    longitude: -122.478599,
    color: "coral",
    icon: "camera",
    images: %w[golden_gate_overlook.jpg golden_gate_sunset.jpg],
    html: <<~HTML
      <h1>Best Sunset Framing</h1>
      <div>The cypress trees naturally frame the south tower of the Golden Gate Bridge, and on foggy evenings Karl the Fog rolls dramatically right beneath the span.</div>
      <ul>
        <li>Bring a light windbreaker even on warm days</li>
        <li>Golden hour hits ~45 minutes before sunset</li>
        <li>Walk down toward Marshall's Beach for low-tide reflection shots</li>
      </ul>
    HTML
  },
  {
    title: "Lands End Trail & Sutro Baths",
    address: "680 Point Lobos Ave, San Francisco, CA",
    latitude: 37.780437,
    longitude: -122.513684,
    color: "emerald",
    icon: "tree",
    images: %w[sutro_baths.jpg],
    html: <<~HTML
      <h1>Coastal Cliff Walk</h1>
      <div>An easy 3-mile out-and-back trail with dramatic Pacific cliffs and sweeping views toward the Marin Headlands.</div>
      <div>Start near the historic <strong>Sutro Baths ruins</strong> and detour down to Mile Rock Beach.</div>
    HTML
  },
  {
    title: "Ferry Building Marketplace",
    address: "1 Ferry Building, Embarcadero, San Francisco, CA",
    latitude: 37.795570,
    longitude: -122.393320,
    color: "indigo",
    icon: "utensils",
    images: %w[ferry_building.jpg],
    html: <<~HTML
      <h1>Saturday Farmers Market</h1>
      <div>Unbeatable local produce, oysters on the bayfront patio, and artisan coffee under the iconic clock tower.</div>
      <ul>
        <li>Blue Bottle Coffee for an iced New Orleans</li>
        <li>Hog Island Oyster Co. — sit outside facing the Bay Bridge</li>
        <li>Acme Bread for sourdough baguettes</li>
      </ul>
    HTML
  },
  {
    title: "Mission Dolores Park",
    address: "Dolores St & 19th St, San Francisco, CA",
    latitude: 37.759617,
    longitude: -122.426904,
    color: "violet",
    icon: "star",
    images: %w[dolores_park.jpg],
    html: <<~HTML
      <h1>Sunny Afternoon Hangout</h1>
      <div>Climb up to the southwest hill near 20th &amp; Church for panoramic views over palm trees and the downtown San Francisco skyline.</div>
    HTML
  }
]

spots.each do |spot|
  marker = example.markers.find_or_initialize_by(title: spot[:title])
  marker.assign_attributes(
    address: spot[:address],
    latitude: spot[:latitude],
    longitude: spot[:longitude],
    color: spot[:color],
    icon: spot[:icon],
    content: spot[:html]
  )
  marker.save!

  desired_filenames = spot[:images]
  current_filenames = marker.photos.map { |p| p.filename.to_s }

  unless current_filenames == desired_filenames
    marker.photos.purge
    desired_filenames.each do |filename|
      path = seed_images_dir.join(filename)
      next unless path.exist?

      marker.photos.attach(
        io: File.open(path),
        filename: filename,
        content_type: "image/jpeg"
      )
    end
  end
end

puts "Seeded example map '/#{example.slug}' with #{example.markers.count} spots and real photography."
