require "test_helper"

class McpTools::GetMerchantsTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @other_family = families(:empty)
  end

  test "tool has correct name and description" do
    assert_equal "get_merchants", McpTools::GetMerchants.name_value
    assert McpTools::GetMerchants.description_value.present?
  end

  test "returns ids and fields for the family" do
    mine = @family.merchants.create!(name: "MCP merchant")
    parsed = call_tool(@family)

    record = parsed.fetch("merchants").find { |r| r["name"] == "MCP merchant" }
    assert_equal mine.id.to_s, record["id"]
  end

  test "returns only the requested family's records" do
    foreign = @other_family.merchants.create!(name: "Foreign merchant")

    ids = call_tool(@family).fetch("merchants").map { |r| r["id"] }
    refute_includes ids, foreign.id.to_s
    assert_equal @family.merchants.pluck(:id).map(&:to_s).sort, ids.sort
    assert_includes call_tool(@other_family).fetch("merchants").map { |r| r["id"] }, foreign.id.to_s
  end

  test "returns error for invalid family_id" do
    result = McpTools::GetMerchants.call(family_id: "nonexistent-uuid", server_context: {})

    assert result.error?
  end

  test "does not return provider merchants that write tools reject" do
    ProviderMerchant.create!(name: "MCP provider merchant", source: "plaid")

    names = call_tool(@family).fetch("merchants").map { |r| r["name"] }

    refute_includes names, "MCP provider merchant"
  end

  private
    def call_tool(family)
      result = McpTools::GetMerchants.call(family_id: family.id, server_context: {})
      refute result.error?
      JSON.parse(result.content.first[:text])
    end
end
