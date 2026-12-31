require "test_helper"

class McpTools::GetTagsTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @other_family = families(:empty)
  end

  test "tool has correct name and description" do
    assert_equal "get_tags", McpTools::GetTags.name_value
    assert McpTools::GetTags.description_value.present?
  end

  test "returns ids and fields for the family" do
    mine = @family.tags.create!(name: "MCP tag")
    parsed = call_tool(@family)

    record = parsed.fetch("tags").find { |r| r["name"] == "MCP tag" }
    assert_equal mine.id.to_s, record["id"]
  end

  test "returns only the requested family's records" do
    foreign = @other_family.tags.create!(name: "Foreign tag")

    ids = call_tool(@family).fetch("tags").map { |r| r["id"] }
    refute_includes ids, foreign.id.to_s
    assert_equal @family.tags.pluck(:id).map(&:to_s).sort, ids.sort
    assert_includes call_tool(@other_family).fetch("tags").map { |r| r["id"] }, foreign.id.to_s
  end

  test "returns error for invalid family_id" do
    result = McpTools::GetTags.call(family_id: "nonexistent-uuid", server_context: {})

    assert result.error?
  end

  private
    def call_tool(family)
      result = McpTools::GetTags.call(family_id: family.id, server_context: {})
      refute result.error?
      JSON.parse(result.content.first[:text])
    end
end
