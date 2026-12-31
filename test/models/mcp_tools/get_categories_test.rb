require "test_helper"

class McpTools::GetCategoriesTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @other_family = families(:empty)
  end

  test "tool has correct name and description" do
    assert_equal "get_categories", McpTools::GetCategories.name_value
    assert McpTools::GetCategories.description_value.present?
  end

  test "returns ids and fields for the family" do
    mine = @family.categories.create!(name: "MCP parent", classification: "income")
    child = @family.categories.create!(name: "MCP child", classification: "income", parent: mine)
    parsed = call_tool(@family)

    record = parsed.fetch("categories").find { |r| r["name"] == "MCP parent" }
    assert_equal mine.id.to_s, record["id"]
    assert_equal "income", record["classification"]
    assert_nil record["parent_id"]
    assert_equal mine.id.to_s, parsed["categories"].find { |r| r["id"] == child.id.to_s }["parent_id"]
  end

  test "returns only the requested family's records" do
    foreign = @other_family.categories.create!(name: "Foreign category")

    ids = call_tool(@family).fetch("categories").map { |r| r["id"] }
    refute_includes ids, foreign.id.to_s
    assert_equal @family.categories.pluck(:id).map(&:to_s).sort, ids.sort
    assert_includes call_tool(@other_family).fetch("categories").map { |r| r["id"] }, foreign.id.to_s
  end

  test "returns error for invalid family_id" do
    result = McpTools::GetCategories.call(family_id: "nonexistent-uuid", server_context: {})

    assert result.error?
  end

  private
    def call_tool(family)
      result = McpTools::GetCategories.call(family_id: family.id, server_context: {})
      refute result.error?
      JSON.parse(result.content.first[:text])
    end
end
