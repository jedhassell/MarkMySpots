class DocsController < ApplicationController
  def show
    @mcp_endpoint = mcp_url
    @base_url = request.base_url
    @tools = McpServer::TOOLS
  end
end
