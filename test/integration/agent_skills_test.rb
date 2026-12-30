# frozen_string_literal: true

require "digest"
require "test_helper"

class AgentSkillsTest < ActionDispatch::IntegrationTest
  test "serves well-known agent-skills index.json and matching SKILL.md with valid SHA-256 digest" do
    get agent_skills_index_path
    assert_response :success
    assert_includes response.content_type, "application/json"
    assert_equal "*", response.headers["Access-Control-Allow-Origin"]
    assert_includes response.headers["Cache-Control"].to_s, "public"

    index = JSON.parse(response.body)
    assert_equal "https://schemas.agentskills.io/discovery/0.2.0/schema.json", index["$schema"]
    assert_equal 1, index["skills"].size

    skill = index["skills"].first
    assert_equal "mark-my-spots", skill["name"]
    assert_equal "skill-md", skill["type"]
    assert skill["description"].present?
    assert_equal "/.well-known/agent-skills/mark-my-spots/SKILL.md", skill["url"]
    assert_match(/\Asha256:[0-9a-f]{64}\z/, skill["digest"])

    get skill["url"]
    assert_response :success
    assert_includes response.content_type, "text/markdown"
    assert_equal "*", response.headers["Access-Control-Allow-Origin"]
    assert_includes response.headers["Cache-Control"].to_s, "public"

    computed_digest = "sha256:#{Digest::SHA256.hexdigest(response.body.b)}"
    assert_equal skill["digest"], computed_digest

    assert_includes response.body, "name: mark-my-spots"
    assert_includes response.body, "description: #{skill['description']}"
    assert_includes response.body, "http://www.example.com/mcp"
    assert_includes response.body, "photos_base64"
    assert_includes response.body, "1600px"

    %w[create_map get_map update_map add_markers update_marker delete_marker search_places].each do |tool_name|
      assert_includes response.body, tool_name
    end
  end

  test "supports HEAD requests and returns 404 for unknown skills" do
    head agent_skills_index_path
    assert_response :success

    head agent_skill_path(name: "mark-my-spots")
    assert_response :success

    get "/.well-known/agent-skills/unknown-skill/SKILL.md"
    assert_response :not_found
  end
end
