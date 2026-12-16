const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { test } = require("node:test");
const { preview, runtimeFiles } = require("../tests/outpost.cjs");

const game = "the_last_legionary";
const installer = path.resolve("../../tools/deploy_web_game.mjs");
const route = "/games/" + game + "/";

function install(root) {
  const repo = path.join(root, "source");
  const webroot = path.join(root, "webroot");
  const copy = path.join(repo, "web_games", game);
  const git = (...args) =>
    execFileSync("git", ["-C", repo, "-c", "maintenance.auto=false", ...args]);
  fs.cpSync(process.cwd(), copy, {
    recursive: true,
    filter(file) {
      if (["node_modules", ".DS_Store", ".git"].includes(path.basename(file))) return false;
      const stat = fs.lstatSync(file);
      assert.ok(stat.isFile() || stat.isDirectory(), file);
      return true;
    },
  });
  git("init", "-qb", "main");
  git("add", "--force", "web_games");
  git("-c", "user.name=Synthetic", "-c", "user.email=synthetic@example.invalid",
    "-c", "commit.gpgsign=false", "commit", "-qm", "Add built game");
  execFileSync(process.execPath, [
    installer, game, "--repo", repo, "--webroot", webroot,
    "--backup-root", path.join(root, "backups"),
  ]);
  return webroot;
}

function verify(webroot) {
  const files = runtimeFiles();
  const entries = new Set();
  for (const file of files) {
    let name = path.join("games", game, file);
    while (name !== ".") {
      entries.add(name);
      name = path.dirname(name);
    }
  }
  assert.deepEqual(fs.readdirSync(webroot, { recursive: true }).sort(), [...entries].sort());
  for (const name of entries) {
    const target = path.join(webroot, name);
    const stat = fs.lstatSync(target);
    const source = path.relative(path.join("games", game), name);
    if (!files.has(source)) {
      assert.ok(stat.isDirectory(), name);
      continue;
    }
    assert.ok(stat.isFile(), name);
    assert.equal(stat.mode & 0o7777, fs.statSync(source).mode & 0o7777, name);
    assert.ok(fs.readFileSync(target).equals(fs.readFileSync(source)), name);
  }
  return files;
}

function serve(webroot, files) {
  const types = {
    ".html": "text/html", ".css": "text/css", ".js": "text/javascript",
    ".woff2": "font/woff2", ".png": "image/png", ".txt": "text/plain",
  };
  const routes = new Map([...files].map((file) => [route + encodeURI(file), file]));
  return http.createServer((request, response) => {
    const file = routes.get(request.url);
    if (!file) return response.writeHead(404).end();
    response.writeHead(200, { "Content-Type": types[path.extname(file)] });
    response.end(fs.readFileSync(path.join(webroot, "games", game, file)));
  });
}

test("install the built game from committed main and play both entry points over HTTP", async () => {
  assert.ok(fs.existsSync(installer), "Missing repository installer " + installer);
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "legionary-release-"));
  const cleanup = () => fs.rmSync(root, { recursive: true, force: true });
  process.once("exit", cleanup);
  let server;
  try {
    const webroot = install(root);
    server = serve(webroot, verify(webroot));
    server.listen(0, "127.0.0.1");
    await once(server, "listening");
    await preview("http://127.0.0.1:" + server.address().port + route);
  } finally {
    if (server?.listening) {
      server.closeAllConnections();
      await new Promise((resolve) => server.close(resolve));
    }
    cleanup();
    process.off("exit", cleanup);
  }
});
