import { buildPolicy, type PolicyDocument } from "./policy";

/** Same contract as BeeSolve realtime-server: authorize({headers,query,clientId}) -> allow | deny. */
export interface AuthorizeRequest {
  readonly headers: Readonly<Record<string, string>>;
  readonly query: Readonly<Record<string, string>>;
  readonly clientId: string;
}

export type AuthorizeResult =
  | { readonly effect: "allow"; readonly deviceId: string; readonly policy: PolicyDocument }
  | { readonly effect: "deny"; readonly reason: string };

/** Looks up the device id for a pairing token. Placeholder until M4 (pairing). */
export type PairingLookup = (token: string) => Promise<string | null>;

export interface AuthorizerConfig {
  readonly region: string;
  readonly account: string;
  readonly lookup: PairingLookup;
}

const idPattern = /^[A-Za-z0-9_-]{1,128}$/;

export function createAuthorizer(config: AuthorizerConfig) {
  return async function authorize(request: AuthorizeRequest): Promise<AuthorizeResult> {
    if (!idPattern.test(request.clientId)) return deny("invalid client id");
    const token = request.headers["x-remote-token"] ?? request.query["token"];
    if (token == null || token === "") return deny("missing token");
    const deviceId = await config.lookup(token);
    if (deviceId == null || !idPattern.test(deviceId)) return deny("unknown device");
    return {
      effect: "allow",
      deviceId,
      policy: buildPolicy({
        region: config.region,
        account: config.account,
        deviceId,
        clientId: request.clientId,
      }),
    };
  };
}

function deny(reason: string): AuthorizeResult {
  return { effect: "deny", reason };
}

/** Device-pairing stub: accepts tokens from an in-memory map. Replace in M4. */
export function stubPairingLookup(devices: Readonly<Record<string, string>>): PairingLookup {
  return async (token) => devices[token] ?? null;
}
