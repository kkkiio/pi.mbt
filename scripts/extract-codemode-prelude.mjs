import { writeFileSync } from "node:fs";
import { PRELUDE_SOURCE } from "../node_modules/@earendil-works/pi-codemode/dist/runtime/prelude-source.js";

writeFileSync(
  new URL("../sdk/codemode/embedded/prelude.js", import.meta.url),
  PRELUDE_SOURCE,
);
