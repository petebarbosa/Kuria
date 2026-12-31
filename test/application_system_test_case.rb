require "test_helper"

# Capybara 3.40 resets the browser with origin "*", which Chrome 158+ rejects. Clear all cookies, and the
# remaining storage of the only origin these tests visit. Remove once a Capybara release fixes
# https://github.com/teamcapybara/capybara/issues/2865.
module ResetStorageWithoutWildcardOrigin
  private
    def execute_cdp(cmd, params = {})
      return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

      types = params[:storageTypes].split(",")
      super("Network.clearBrowserCookies") if types.delete("cookies")
      super(cmd, params.merge(origin: Capybara.current_session.server.base_url, storageTypes: types.join(","))) if types.any?
    end
end
Capybara::Selenium::Driver::ChromeDriver.prepend(ResetStorageWithoutWildcardOrigin)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  setup do
    Capybara.default_max_wait_time = 5
  end

  driven_by :selenium, using: ENV["CI"].present? ? :headless_chrome : ENV.fetch("E2E_BROWSER", :chrome).to_sym, screen_size: [ 1400, 1400 ]

  private

    def sign_in(user)
      visit new_session_path
      within "form" do
        fill_in "Email", with: user.email
        fill_in "Password", with: user_password_test
        click_on "Log in"
      end

      # Trigger Capybara's wait mechanism to avoid timing issues with logins
      find("h1", text: "Welcome back, #{user.first_name}")
    end

    def login_as(user)
      sign_in(user)
    end

    def sign_out
      find("#user-menu").click
      click_button "Logout"

      # Trigger Capybara's wait mechanism to avoid timing issues with logout
      find("h2", text: "Sign in to your account")
    end

    def within_testid(testid)
      within "[data-testid='#{testid}']" do
        yield
      end
    end
end
