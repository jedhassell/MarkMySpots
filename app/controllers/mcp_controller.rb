# frozen_string_literal: true

class McpController < ActionController::API
  class_attribute :geocoder, default: PlaceGeocoder
  class_attribute :photo_loader, default: McpPhotoLoader

  before_action :set_mcp_headers

  rate_limit to: 60,
    within: 1.minute,
    only: :handle,
    if: -> { request.post? },
    by: -> { request.headers["CF-Connecting-IP"].presence || request.remote_ip },
    with: -> {
      render json: {
        jsonrpc: "2.0",
        id: nil,
        error: { code: -32000, message: "Rate limit exceeded. Please wait a minute and try again." }
      }, status: :too_many_requests
    }

  def handle
    case request.request_method
    when "OPTIONS", "DELETE"
      head :no_content
    when "GET"
      response.set_header("Allow", "POST, DELETE, OPTIONS")
      render json: {
        jsonrpc: "2.0",
        id: nil,
        error: { code: -32000, message: "Method not allowed. Use POST for JSON-RPC MCP requests." }
      }, status: :method_not_allowed
    when "POST"
      handle_post
    end
  end

  private

  def handle_post
    parsed = JSON.parse(request.raw_post)
    server = McpServer.new(base_url: request.base_url, geocoder: self.class.geocoder, photo_loader: self.class.photo_loader)

    if parsed.is_a?(Array)
      if parsed.empty?
        return render json: { jsonrpc: "2.0", id: nil, error: { code: -32600, message: "Invalid Request" } }, status: :bad_request
      end

      responses = []
      parsed.each do |item|
        result, version = server.handle_message(item)
        response.set_header("MCP-Protocol-Version", version) if version.present?
        responses << result if result
      end

      responses.empty? ? head(:accepted) : render(json: responses)
    else
      result, version = server.handle_message(parsed)
      response.set_header("MCP-Protocol-Version", version) if version.present?
      result.nil? ? head(:accepted) : render(json: result)
    end
  rescue JSON::ParserError
    render json: {
      jsonrpc: "2.0",
      id: nil,
      error: { code: -32700, message: "Parse error" }
    }, status: :bad_request
  end

  def set_mcp_headers
    requested = request.headers["MCP-Protocol-Version"].presence
    negotiated = McpServer::SUPPORTED_PROTOCOL_VERSIONS.include?(requested) ? requested : McpServer::DEFAULT_PROTOCOL_VERSION

    response.set_header("Cache-Control", "no-store")
    response.set_header("Access-Control-Allow-Origin", "*")
    response.set_header("Access-Control-Allow-Methods", "POST, GET, DELETE, OPTIONS")
    response.set_header("Access-Control-Allow-Headers", "Content-Type, Accept, MCP-Protocol-Version, Mcp-Session-Id, Mcp-Method, Mcp-Name, Authorization")
    response.set_header("Access-Control-Expose-Headers", "MCP-Protocol-Version, Mcp-Session-Id")
    response.set_header("MCP-Protocol-Version", negotiated)
  end
end
