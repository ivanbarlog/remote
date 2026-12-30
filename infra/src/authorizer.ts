import { buildPolicy, isClientIdOf, type PolicyDocument, type Role } from "./policy";

/**
 * Adapted from the BeeSolve realtime-server contract. Native clients connect directly to the
 * IoT endpoint, so the credential is the MQTT password.
 */
export interface AuthorizeRequest {
  readonly clientId: string;
  readonly username?: string;
  readonly password?: string;
}

export type AuthorizeResult =
  | { readonly effect: "allow"; readonly deviceId: string; readonly role: Role; readonly policy: PolicyDocument }
  | { readonly effect: "deny"; readonly reason: string };

export interface PairedToken {
  readonly deviceId: string;
  readonly role: Role;
}

/** Looks up the device and role for a token. M4 replaces issuing with QR pairing, the lookup stays. */
export type PairingLookup = (token: string) => Promise<PairedToken | null>;

export interface AuthorizerConfig {
  readonly region: string;
  readonly account: string;
  readonly lookup: PairingLookup;
}

const idPattern = /^[A-Za-z0-9_-]{1,128}$/;

export function createAuthorizer(config: AuthorizerConfig) {
  return async function authorize(request: AuthorizeRequest): Promise<AuthorizeResult> {
    if (!idPattern.test(request.clientId)) return deny("invalid client id");
    const token = request.password;
    if (token == null || token === "") return deny("missing token");
    const paired = await config.lookup(token);
    if (paired == null || !idPattern.test(paired.deviceId)) return deny("unknown device");
    const { deviceId, role } = paired;
    if (!isClientIdOf({ role, deviceId, clientId: request.clientId })) return deny("client id does not match role and device");
    return {
      effect: "allow",
      deviceId,
      role,
      policy: buildPolicy({
        region: config.region,
        account: config.account,
        deviceId,
        role,
        clientId: request.clientId,
      }),
    };
  };
}

function deny(reason: string): AuthorizeResult {
  return { effect: "deny", reason };
}

/** In-memory lookup for tests. */
export function stubPairingLookup(tokens: Readonly<Record<string, PairedToken>>): PairingLookup {
  return async (token) => tokens[token] ?? null;
}
