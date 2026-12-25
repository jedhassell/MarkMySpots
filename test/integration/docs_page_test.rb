# frozen_string_literal: true

require "test_helper"

class DocsPageTest < ActionDispatch::IntegrationTest
  test "renders /docs with Remote MCP and WebMCP guides and examples" do
    get docs_path
    assert_response :success

    assert_includes response.body, "http://www.example.com/mcp"
    assert_includes response.body, "Remote MCP"
    assert_includes response.body, "Browser WebMCP"
    assert_includes response.body, "curl -X POST"
    assert_includes response.body, "unlock_map"
    assert_includes response.body, "document.modelContext"

    %w[create_map get_map update_map add_markers update_marker delete_marker search_places get_current_map focus_marker].each do |tool_name|
      assert_includes response.body, tool_name
    end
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
