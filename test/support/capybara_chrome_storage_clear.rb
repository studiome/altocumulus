# Chrome 158 rejects the wildcard origin ("*") that Capybara 3.40.0 passes to
# Storage.clearDataForOrigin in ChromeDriver#reset!, which makes every system
# test error out. Clear all cookies explicitly and clear storage for the app
# server's origin instead. Remove this once Capybara fixes it upstream.
module CapybaraChromeStorageClear
  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    server = Capybara.current_session.server
    return unless server

    super(cmd, **params.merge(origin: server.base_url.chomp("/")))
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(CapybaraChromeStorageClear)
