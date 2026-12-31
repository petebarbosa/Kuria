require "test_helper"

class McpTools::GetTransactionsTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @account = @family.accounts.create!(name: "MCP test account", balance: 1000, currency: "USD", accountable: Depository.new)
  end

  test "tool has correct name and description" do
    assert_equal "get_transactions", McpTools::GetTransactions.name_value
    assert McpTools::GetTransactions.description_value.present?
  end

  test "returns transactions for a family" do
    create_transaction(account: @account, name: "Test purchase", date: Date.current, amount: 50)

    result = McpTools::GetTransactions.call(
      family_id: @family.id,
      page: 1,
      order: "desc",
      server_context: {}
    )

    assert result.is_a?(MCP::Tool::Response)
    refute result.error?
    parsed = JSON.parse(result.content.first[:text])
    assert parsed["transactions"].any? { |t| t["account"] == "MCP test account" }
  end

  test "returns entry, account, category, merchant and tag ids" do
    category = @family.categories.create!(name: "MCP ids category")
    merchant = @family.merchants.create!(name: "MCP ids merchant")
    tag = @family.tags.create!(name: "MCP ids tag")
    entry = create_transaction(account: @account, name: "Ids purchase", date: Date.current, amount: 50, category: category, merchant: merchant, tags: [ tag ])

    txn = fetch_transactions.find { |t| t["entry_id"] == entry.id.to_s }

    assert_equal @account.id, txn["account_id"]
    assert_equal category.id.to_s, txn["category_id"]
    assert_equal merchant.id.to_s, txn["merchant_id"]
    assert_equal [ tag.id.to_s ], txn["tag_ids"]
  end

  test "does not return ids of provider merchants that write tools reject" do
    provider_merchant = ProviderMerchant.create!(name: "MCP provider merchant", source: "plaid")
    entry = create_transaction(account: @account, name: "Provider purchase", date: Date.current, amount: 10, merchant: provider_merchant)

    txn = fetch_transactions.find { |t| t["entry_id"] == entry.id.to_s }

    assert_nil txn["merchant_id"]
    assert_equal "MCP provider merchant", txn["merchant"]
  end

  test "returns error for invalid family_id" do
    result = McpTools::GetTransactions.call(
      family_id: "nonexistent-uuid",
      page: 1,
      order: "desc",
      server_context: {}
    )

    assert result.is_a?(MCP::Tool::Response)
    assert result.error?
  end

  private
    def fetch_transactions
      result = McpTools::GetTransactions.call(family_id: @family.id, page: 1, order: "desc", server_context: {})
      JSON.parse(result.content.first[:text]).fetch("transactions")
    end
end
