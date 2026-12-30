# frozen_string_literal: true

require "digest"
require "json"

class AgentSkillsController < ActionController::API
  SCHEMA_URI = "https://schemas.agentskills.io/discovery/0.2.0/schema.json"
  SKILL_NAME = "mark-my-spots"
  SKILL_DESCRIPTION = "Create and manage interactive maps and pinned spots on Mark My Spots via its stateless MCP HTTP endpoint (no account required)."

  before_action :set_discovery_headers

  def index
    skill_body = render_skill_markdown(request.base_url)
    digest = "sha256:#{Digest::SHA256.hexdigest(skill_body.b)}"

    render json: {
      "$schema" => SCHEMA_URI,
      "skills" => [
        {
          "name" => SKILL_NAME,
          "type" => "skill-md",
          "description" => SKILL_DESCRIPTION,
          "url" => "/.well-known/agent-skills/#{SKILL_NAME}/SKILL.md",
          "digest" => digest
        }
      ]
    }, content_type: "application/json; charset=utf-8"
  end

  def show
    return head :not_found unless params[:name] == SKILL_NAME

    render plain: render_skill_markdown(request.base_url), content_type: "text/markdown; charset=utf-8"
  end

  private

  def set_discovery_headers
    expires_in 1.hour, public: true
    response.set_header("Access-Control-Allow-Origin", "*")
    response.set_header("Access-Control-Allow-Methods", "GET, HEAD")
  end

  def render_skill_markdown(base_url)
    clean_base = base_url.to_s.sub(%r{/+\z}, "")
    mcp_url = "#{clean_base}/mcp"
    basemaps = Map::BASEMAPS.keys.join(", ")
    colors = Marker::COLORS.keys.join(", ")
    icons = Marker::ICONS.keys.join(", ")
    max_markers = McpServer::MAX_MARKERS_PER_CALL
    max_photos = McpServer::MAX_PHOTOS_PER_MARKER
    max_photo_mb = McpPhotoLoader::MAX_BASE64_BYTES / 1.megabyte
    max_dim = McpPhotoLoader::MAX_IMAGE_DIMENSION

    mcp_config = JSON.pretty_generate({
      mcpServers: {
        SKILL_NAME => {
          type: "http",
          url: mcp_url
        }
      }
    })

    curl_example = JSON.generate({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: {
        name: "create_map",
        arguments: {
          title: "SF Coffee Stops",
          description: "Quick morning stops in San Francisco",
          markers: [
            {
              title: "Sightglass Coffee",
              address: "270 7th St, San Francisco, CA",
              latitude: 37.7771,
              longitude: -122.4085,
              icon: "coffee",
              color: "amber",
              notes: "Try the cold brew."
            }
          ]
        }
      }
    })

    tool_lines = McpServer::TOOLS.map do |tool|
      "- `#{tool[:name]}` — #{tool[:description]}"
    end.join("\n")

    <<~MARKDOWN
      ---
      name: #{SKILL_NAME}
      description: #{SKILL_DESCRIPTION}
      ---

      # Mark My Spots

      Create and manage shareable interactive maps and pinned spots on Mark My Spots using its stateless MCP Streamable HTTP endpoint. No account, API key, or local package is required.

      ## Endpoint

      - **MCP URL:** `#{mcp_url}`
      - **Protocol:** Stateless Streamable HTTP (JSON-RPC 2.0 via `POST`)
      - **Auth:** None required (protected maps accept an optional `edit_secret` argument on mutations)
      - **Docs:** `#{clean_base}/docs`

      ## MCP Client Config

      ```json
      #{mcp_config}
      ```

      ## Direct HTTP Example (No MCP Client Needed)

      ```bash
      curl -sS -X POST "#{mcp_url}" \\
        -H "Content-Type: application/json" \\
        -d '#{curl_example}'
      ```

      ## Available Tools

      #{tool_lines}

      ## Valid Option Values

      - **Basemaps:** #{basemaps}
      - **Pin colors:** #{colors}
      - **Pin icons:** #{icons}

      ## Guidelines

      - **Coordinates required:** Always include `latitude` and `longitude` for every marker directly. Only call `search_places` when coordinates are genuinely unknown.
      - **Batch size:** Up to #{max_markers} markers per `create_map` or `add_markers` call.
      - **Photos:** Upload up to #{max_photos} photos per marker via `photos_base64` (JPEG, PNG, WebP, or GIF; max #{max_photo_mb} MB decoded each). Download any remote images client-side first and resize large photos to web size (max #{max_dim}px on the longest side, JPEG/WebP ~80% quality); oversized uploads are auto-scaled server-side.
      - **Keys & privacy:** Protected maps require `edit_secret` on `update_map`, `add_markers`, `update_marker`, and `delete_marker`. Never echo or print Map Edit Keys in responses.
      - **Share the result:** Always include the returned live map URL (`#{clean_base}/<slug>`) in your reply.
    MARKDOWN
  end
end
