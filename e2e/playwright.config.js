import {defineConfig, devices} from "@playwright/test"

const port = 4100

export default defineConfig({
  testDir: "tests",
  fullyParallel: true,
  forbidOnly: true,
  // A test that fails now and then is a bug, so nothing is retried.
  retries: 0,
  workers: 4,
  timeout: 60_000,
  expect: {timeout: 10_000},
  reporter: "list",
  use: {baseURL: `http://localhost:${port}`, trace: "retain-on-failure"},
  projects: [
    {name: "chromium", use: devices["Desktop Chrome"]},
    {name: "firefox", use: devices["Desktop Firefox"]},
  ],
  // The app itself, in the development environment, with an empty database of its own.
  webServer: {
    command: "mix do ecto.drop --quiet + ecto.create --quiet + ecto.migrate --quiet + assets.build + phx.server",
    cwd: "..",
    env: {MIX_ENV: "dev", DATABASE_NAME: "auction_house_e2e", PORT: String(port)},
    url: `http://localhost:${port}/help`,
    timeout: 120_000,
    reuseExistingServer: false,
  },
})
