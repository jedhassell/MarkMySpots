# frozen_string_literal: true

require "test_helper"

class WebmcpTest < ActionDispatch::IntegrationTest
  test "homepage mounts webmcp controller without current map values" do
    get root_path
    assert_response :success
    assert_select 'body[data-controller="webmcp"][data-webmcp-endpoint-value="/mcp"]'
    assert_select "body[data-webmcp-current-slug-value]", count: 0
  end

  test "map page exposes current map context and declarative unlock form attributes" do
    map = Map.create!(title: "WebMCP Demo Map", slug: "webmcp-demo", edit_secret: "demo-key")

    get map_path(map.slug)
    assert_response :success
    assert_select 'body[data-controller="webmcp"][data-webmcp-endpoint-value="/mcp"][data-webmcp-current-slug-value="webmcp-demo"][data-webmcp-current-title-value="WebMCP Demo Map"]'
    assert_select 'form[toolname="unlock_map"][tooldescription]'
    assert_select 'input[type="password"][name="edit_secret"][toolparamdescription]'
  end

  test "metrics and manage-key pages disable webmcp" do
    get metrics_path
    assert_response :success
    assert_select 'body[data-controller="webmcp"]', count: 0

    map = Map.create!(title: "Private Key Map", slug: "private-key-map")
    token = map.generate_token_for(:manage_edit_key)

    get manage_map_key_path(map.slug, token: token)
    assert_response :success
    assert_select 'body[data-controller="webmcp"]', count: 0
  end
end
