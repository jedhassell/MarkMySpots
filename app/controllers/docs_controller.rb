class DocsController < ApplicationController
  def show
    @mcp_endpoint = mcp_url
    @base_url = request.base_url
    @example_map = Map.find_by(slug: "example")
    @tools = McpServer::TOOLS
  end
end
