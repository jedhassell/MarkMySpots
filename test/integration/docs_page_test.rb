# frozen_string_literal: true

require "test_helper"

class DocsPageTest < ActionDispatch::IntegrationTest
  test "renders /docs with TL;DR MCP setup, example prompt, and example map link" do
    get docs_path
    assert_response :success

    assert_includes response.body, "http://www.example.com/mcp"
    assert_includes response.body, "Add custom MCP server"
    assert_includes response.body, "No authentication"
    assert_includes response.body, "San Francisco Weekend Guide"
    assert_select 'a[href="/example"]'

    %w[create_map get_map update_map add_markers update_marker delete_marker search_places].each do |tool_name|
      assert_includes response.body, tool_name
    end

    assert_not_includes response.body, "document.modelContext"
    assert_not_includes response.body, "focus_marker"
  end

  test "homepage does not link to /docs yet" do
    get root_path
    assert_response :success
    assert_select 'a[href="/docs"]', count: 0
  end

  test "reserves docs slug" do
    map = Map.new(title: "Docs Conflict", slug: "docs")
    assert_not map.valid?
    assert_includes map.errors[:slug], "is reserved"

    post maps_path, params: { map: { title: "Docs Conflict", slug: "docs" } }
    assert_response :unprocessable_entity
  end
end
