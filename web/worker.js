// Run the shared Python optimizer off the UI thread. Only the runtime and
// its packages come from the CDN. The project stays inside this worker.
const runtimeURL = "https://cdn.jsdelivr.net/pyodide/v0.29.3/full/";
let runtimePromise;

async function initialize() {
  importScripts(runtimeURL + "pyodide.js");
  const python = await loadPyodide({ indexURL: runtimeURL });
  const source = await fetch("./scheduler.py");
  if (!source.ok) throw new Error("Could not load the scheduling module.");
  python.FS.writeFile("/home/pyodide/scheduler.py", await source.text(), { encoding: "utf8" });
  await python.loadPackage("scipy");
  python.runPython("from scheduler import solve_json");
  return python;
}

self.onmessage = async ({ data }) => {
  try {
    runtimePromise ??= initialize();
    const python = await runtimePromise;
    const solve = python.globals.get("solve_json");
    try {
      self.postMessage({ result: JSON.parse(solve(JSON.stringify(data))) });
    } finally {
      solve.destroy();
    }
  } catch (error) {
    console.error(error);
    self.postMessage({ error: "The browser solver could not run. Check your connection or use the local Python launcher." });
  }
};
