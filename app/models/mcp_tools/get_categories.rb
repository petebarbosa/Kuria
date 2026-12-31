class McpTools::GetCategories < MCP::Tool
  tool_name "get_categories"

  description "List all categories for a family. Returns each category's id (use it as category_id in create_transaction, update_transaction and create_or_update_budget_category), name, classification (income or expense) and parent_id."

  input_schema(
    properties: {
      family_id: { type: "string", description: "The family ID to scope the query" }
    },
    required: %w[family_id]
  )

  def self.call(server_context:, **params)
    family = McpTools::Base.resolve_family(params[:family_id])

    data = {
      categories: family.categories.alphabetically.map do |record|
        { id: record.id.to_s, name: record.name, classification: record.classification, parent_id: record.parent_id&.to_s }
      end
    }

    MCP::Tool::Response.new([ { type: "text", text: data.to_json } ])
  rescue ArgumentError => e
    MCP::Tool::Response.new([ { type: "text", text: e.message } ], error: true)
  rescue => e
    MCP::Tool::Response.new([ { type: "text", text: "Error querying categories: #{e.message}" } ], error: true)
  end
end
