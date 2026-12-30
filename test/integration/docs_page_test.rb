# frozen_string_literal: true

require "test_helper"

class DocsPageTest < ActionDispatch::IntegrationTest
  test "renders /docs with TL;DR MCP setup, example prompt, example map link, and MCP details section" do
    get docs_path
    assert_response :success

    assert_includes response.body, "Use AI to create maps"
    assert_includes response.body, "http://www.example.com/mcp"
    assert_includes response.body, "Add custom MCP server"
    assert_includes response.body, "No authentication"
    assert_includes response.body, "San Francisco Weekend Guide"
    assert_includes response.body, "MCP details"
    assert_not_includes response.body, "photo_urls"
    assert_includes response.body, "photos_base64"
    assert_includes response.body, "1600px"
    assert_includes response.body, "npx skills add http://www.example.com"
    assert_select 'a[href="/.well-known/agent-skills/index.json"]'
    assert_select 'a[href="/.well-known/agent-skills/mark-my-spots/SKILL.md"]'
    assert_select 'a[href="/example"]'
    assert_select "details", count: 0

    %w[create_map get_map update_map add_markers update_marker delete_marker search_places].each do |tool_name|
      assert_includes response.body, tool_name
    end

    assert_not_includes response.body, "Private by default"
    assert_not_includes response.body, "in_sitemap"
    assert_not_includes response.body, "document.modelContext"
    assert_not_includes response.body, "focus_marker"
  end

  test "homepage links to /docs" do
    get root_path
    assert_response :success
    assert_select 'a[href="/docs"]'
  end

  test "reserves docs slug" do
    map = Map.new(title: "Docs Conflict", slug: "docs")
    assert_not map.valid?
    assert_includes map.errors[:slug], "is reserved"

    post maps_path, params: { map: { title: "Docs Conflict", slug: "docs" } }
    assert_response :unprocessable_entity
  end
end
