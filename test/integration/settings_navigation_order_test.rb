require "test_helper"

class SettingsNavigationOrderTest < ActionDispatch::IntegrationTest
  setup do
    sign_in users(:family_admin)
  end

  test "previous and next follow the sidebar order when self hosted" do
    with_self_hosting do
      assert_footer_follows_sidebar includes: settings_hosting_path
    end
  end

  test "previous and next follow the sidebar order when managed" do
    with_payments_enabled(true) do
      assert_footer_follows_sidebar includes: settings_billing_path
    end
  end

  private
    def assert_footer_follows_sidebar(includes:)
      get settings_profile_path
      assert_response :success

      sidebar_paths = css_select("nav section ul li a").map { |link| link["href"] }
      assert_includes sidebar_paths, includes

      view = @controller.view_context
      footer_paths = SettingsHelper::SETTINGS_ORDER
        .select { |setting| setting[:condition].nil? || view.send(setting[:condition]) }
        .map { |setting| view.send(setting[:path]) }

      assert_equal sidebar_paths, footer_paths
    end
end
