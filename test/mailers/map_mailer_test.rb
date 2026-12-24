require "test_helper"

class MapMailerTest < ActionMailer::TestCase
  test "open map email includes map link and manage map key link" do
    map = Map.create!(title: "North Bay Breweries", slug: "north-bay-breweries")
    email = MapMailer.map_created(map, "creator@example.com")

    assert_emails 1 do
      email.deliver_now
    end

    assert_equal [ "creator@example.com" ], email.to
    assert_equal %(Your map "North Bay Breweries" is live on Mark My Spots), email.subject

    [ email.html_part.body.to_s, email.text_part.body.to_s ].each do |body|
      assert_includes body, "http://www.example.com/north-bay-breweries"
      assert_includes body, "/north-bay-breweries/manage-key?token="
      assert_includes body, "Manage Map Key"
      assert_includes body, "map edit key configuration"
    end
  end

  test "protected map email omits edit key and includes manage map key link" do
    map = Map.create!(
      title: "Secret Spots",
      slug: "secret-spots",
      edit_secret: "super-secret-pass-99"
    )
    email = MapMailer.map_created(map, "creator@example.com")

    assert_emails 1 do
      email.deliver_now
    end

    [ email.html_part.body.to_s, email.text_part.body.to_s ].each do |body|
      assert_includes body, "http://www.example.com/secret-spots"
      assert_includes body, "/secret-spots/manage-key?token="
      assert_includes body, "Manage Map Key"
      assert_not_includes body, "super-secret-pass-99"
      assert_not_includes body, "?secret="
    end
  end
end
