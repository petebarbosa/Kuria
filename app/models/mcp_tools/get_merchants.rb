class McpTools::GetMerchants < MCP::Tool
  tool_name "get_merchants"

  description "List the family's own merchants. Returns each merchant's id (use it as merchant_id in create_transaction and update_transaction) and name."

  input_schema(
    properties: {
      family_id: { type: "string", description: "The family ID to scope the query" }
    },
    required: %w[family_id]
  )

  def self.call(server_context:, **params)
    family = McpTools::Base.resolve_family(params[:family_id])

    data = {
      merchants: family.merchants.alphabetically.map do |record|
        { id: record.id.to_s, name: record.name }
      end
    }

    MCP::Tool::Response.new([ { type: "text", text: data.to_json } ])
  rescue ArgumentError => e
    MCP::Tool::Response.new([ { type: "text", text: e.message } ], error: true)
  rescue => e
    MCP::Tool::Response.new([ { type: "text", text: "Error querying merchants: #{e.message}" } ], error: true)
  end
end
