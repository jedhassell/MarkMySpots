require "test_helper"

class MapTest < ActiveSupport::TestCase
  test "normalizes slug from title when slug is blank" do
    map = Map.create!(title: "Tokyo Ramen & Coffee!")
    assert_equal "tokyo-ramen-coffee", map.slug
    assert map.open_for_editing?
    assert_not map.secret_protected?
  end

  test "hashes edit secret and authenticates accurately" do
    map = Map.create!(title: "Secret Spots", slug: "secret-spots", edit_secret: "alpine-trail-4242")
    assert map.secret_protected?
    assert_not map.open_for_editing?
    assert_not_equal "alpine-trail-4242", map.edit_secret_digest

    assert map.authenticate_edit_secret("alpine-trail-4242")
    assert map.authenticate_edit_secret("  alpine-trail-4242  ")
    assert_not map.authenticate_edit_secret("wrong-secret")
    assert_not map.authenticate_edit_secret("")
  end

  test "can remove edit secret to make map open" do
    map = Map.create!(title: "Protected Map", slug: "protected-map", edit_secret: "my-secret")
    assert map.secret_protected?

    map.update!(remove_edit_secret: "1")
    assert map.open_for_editing?
    assert map.authenticate_edit_secret(nil)
  end

  test "rejects reserved slugs" do
    map = Map.new(title: "Admin", slug: "admin")
    assert_not map.valid?
    assert_includes map.errors[:slug], "is reserved"
  end

  test "preserves underscores in legacy slugs" do
    map = Map.create!(title: "San Francisco Recs", slug: "san_francisco_recs")
    assert_equal "san_francisco_recs", map.slug
  end
end
