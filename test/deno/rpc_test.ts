import type { RpcContext } from "../../_build/contract-work/rpc/typescript/rpc.ts";
import * as OrganizationManager from "../../_build/contract-work/rpc/typescript/organizationmanager.ts";
let calls = 0;
const admin: RpcContext = {
  async invoke(service, method, payload) {
    if (service !== "OrganizationManager" || method !== "archive_user" || payload !== '["5",true]') throw new Error("Wrong dispatch");
    calls++;
    return '["Success",null]';
  },
};
const employee: RpcContext = { async invoke() { return '["NotAllowed",null]'; } };
const request = { user_id: "5", is_archived: true };
if ((await OrganizationManager.archive_user(admin, request)).tag !== "Success") throw new Error("Admin result");
if ((await OrganizationManager.archive_user(employee, request)).tag !== "NotAllowed") throw new Error("Domain refusal");
const failure = new Error("transport unavailable");
try {
  await OrganizationManager.archive_user({ async invoke() { throw failure; } }, request);
  throw new Error("Transport failure accepted");
} catch (error) { if (error !== failure) throw error; }
let rejected = false;
try { await OrganizationManager.archive_user({ async invoke() { return '["Unknown",null]'; } }, request); }
catch { rejected = true; }
if (!rejected || calls !== 1) throw new Error("Malformed response accepted");
console.log("TypeScript RPC: actor contexts, snake_case, cross-module codecs, domain refusal and failure checks passed");
