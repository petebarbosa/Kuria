class McpTools::GetTags < MCP::Tool
  tool_name "get_tags"

  description "List all tags for a family. Returns each tag's id and name. Tag names are what get_transactions accepts in its tags filter."

  input_schema(
    properties: {
      family_id: { type: "string", description: "The family ID to scope the query" }
    },
    required: %w[family_id]
  )

  def self.call(server_context:, **params)
    family = McpTools::Base.resolve_family(params[:family_id])

    data = {
      tags: family.tags.alphabetically.map do |record|
        { id: record.id.to_s, name: record.name }
      end
    }

    MCP::Tool::Response.new([ { type: "text", text: data.to_json } ])
  rescue ArgumentError => e
    MCP::Tool::Response.new([ { type: "text", text: e.message } ], error: true)
  rescue => e
    MCP::Tool::Response.new([ { type: "text", text: "Error querying tags: #{e.message}" } ], error: true)
  end
end
