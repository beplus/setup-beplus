// A private git host for private.sh: `git http-backend` behind basic auth, on a free port of 127.0.0.1.
//   node private-host.mjs <directory of repositories> <token> <request log> <file to write the port to>
import { spawn } from "node:child_process";
import { appendFileSync, renameSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";

const [root, token, log, portFile] = process.argv.slice(2);
const wanted = `basic ${Buffer.from(`x-access-token:${token}`).toString("base64")}`;

const server = createServer((request, response) => {
  const [scheme, value] = (request.headers.authorization ?? "").split(" ");
  const allowed = `${scheme.toLowerCase()} ${value}` === wanted;
  appendFileSync(log, `${allowed ? 200 : 401} ${request.method} ${request.url}\n`);
  if (!allowed) {
    response.writeHead(401, { "www-authenticate": 'Basic realm="git"' });
    response.end();
    return;
  }
  const url = new URL(request.url, "http://host");
  const backend = spawn("git", ["http-backend"], {
    env: {
      ...process.env,
      GIT_PROJECT_ROOT: root,
      GIT_HTTP_EXPORT_ALL: "1",
      PATH_INFO: url.pathname,
      QUERY_STRING: url.search.slice(1),
      REQUEST_METHOD: request.method,
      CONTENT_TYPE: request.headers["content-type"] ?? "",
      HTTP_CONTENT_ENCODING: request.headers["content-encoding"] ?? "",
      GIT_PROTOCOL: request.headers["git-protocol"] ?? "",
    },
  });
  request.pipe(backend.stdin);
  const chunks = [];
  backend.stdout.on("data", (chunk) => chunks.push(chunk));
  backend.on("close", () => {
    // CGI: headers, an empty line, the body.
    const answer = Buffer.concat(chunks);
    const end = answer.indexOf("\r\n\r\n");
    let status = 200;
    for (const line of answer.subarray(0, Math.max(end, 0)).toString().split("\r\n").filter(Boolean)) {
      const at = line.indexOf(": ");
      if (line.slice(0, at) === "Status") status = Number(line.slice(at + 2, at + 5));
      else response.setHeader(line.slice(0, at), line.slice(at + 2));
    }
    response.writeHead(end < 0 ? 500 : status);
    response.end(answer.subarray(end + 4));
  });
});
server.listen(0, "127.0.0.1", () => {
  writeFileSync(`${portFile}.new`, String(server.address().port));
  renameSync(`${portFile}.new`, portFile);
});
