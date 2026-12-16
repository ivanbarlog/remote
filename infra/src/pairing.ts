import type { Role } from "./policy";

/**
 * Pairing core, independent of how requests arrive. The Lambda Function URL adapter (pairing-handler.ts)
 * uses it today. An IoT adapter can call the same two functions later (see docs/adr-007-pairing-transport.md).
 *
 * 1. The agent, authenticated by its own token, registers an offer: the SHA-256 of a redeem key it derived
 *    from the QR secret. The server never sees the QR secret, so it cannot complete the Noise pairing itself.
 * 2. The phone presents the redeem key once and receives a phone token for that device.
 */
export interface PairingService {
  readonly offer: (props: { readonly agentToken: string; readonly redeemKeyHash: string }) => Promise<OfferResult>;
  readonly redeem: (props: { readonly redeemKey: string; readonly phoneKey: string }) => Promise<RedeemResult>;
  /** Agent: revokes every IoT token issued to `phoneKey` on the agent's device. */
  readonly revoke: (props: { readonly agentToken: string; readonly phoneKey: string }) => Promise<RevokeResult>;
}

export type RevokeResult = { readonly kind: "revoked"; readonly count: number } | { readonly kind: "unauthorized" };

export type OfferResult =
  | { readonly kind: "created"; readonly deviceId: string; readonly expiresAt: Date }
  | { readonly kind: "unauthorized" }
  | { readonly kind: "throttled" };

export type RedeemResult =
  | { readonly kind: "redeemed"; readonly deviceId: string; readonly token: string }
  | { readonly kind: "invalid" };

export interface TokenOwner {
  readonly deviceId: string;
  readonly role: Role;
}

/** One-time offers. Backed by `@beesolve/action-tokens` in production. */
export interface OfferStore {
  /** Throws `OfferThrottled` when the device created an offer less than `throttleSeconds` ago. */
  readonly create: (props: {
    readonly deviceId: string;
    readonly redeemKeyHash: string;
    readonly expiresAt: Date;
    readonly throttleSeconds: number;
  }) => Promise<void>;
  /** Uses up the offer. Returns its device, or null when unknown, expired or already used. */
  readonly take: (redeemKeyHash: string) => Promise<string | null>;
}

export class OfferThrottled extends Error {
  constructor() {
    super("pairing offer throttled");
  }
}

/** Device credentials. Backed by the `Tokens` table in production. */
export interface CredentialStore {
  readonly lookup: (token: string) => Promise<TokenOwner | null>;
  /** Stores a new token for the phone and returns it. */
  readonly issuePhone: (props: { readonly deviceId: string; readonly phoneKey: string }) => Promise<string>;
  /** Marks the phone's tokens on this device revoked and returns how many changed. */
  readonly revokePhone: (props: { readonly deviceId: string; readonly phoneKey: string }) => Promise<number>;
}

export interface PairingServiceProps {
  readonly offers: OfferStore;
  readonly credentials: CredentialStore;
  readonly hash: (value: string) => string;
  readonly now?: () => Date;
}

export const offerLifetimeSeconds = 300;
export const offerThrottleSeconds = 10;

export function createPairingService(props: PairingServiceProps): PairingService {
  const now = props.now ?? (() => new Date());
  return {
    offer: async ({ agentToken, redeemKeyHash }) => {
      const owner = await props.credentials.lookup(agentToken);
      if (owner == null || owner.role !== "agent") return { kind: "unauthorized" };
      const expiresAt = new Date(now().getTime() + offerLifetimeSeconds * 1000);
      try {
        await props.offers.create({
          deviceId: owner.deviceId,
          redeemKeyHash,
          expiresAt,
          throttleSeconds: offerThrottleSeconds,
        });
      } catch (error) {
        if (error instanceof OfferThrottled) return { kind: "throttled" };
        throw error;
      }
      return { kind: "created", deviceId: owner.deviceId, expiresAt };
    },
    redeem: async ({ redeemKey, phoneKey }) => {
      const deviceId = await props.offers.take(props.hash(redeemKey));
      if (deviceId == null) return { kind: "invalid" };
      const token = await props.credentials.issuePhone({ deviceId, phoneKey });
      return { kind: "redeemed", deviceId, token };
    },
    revoke: async ({ agentToken, phoneKey }) => {
      const owner = await props.credentials.lookup(agentToken);
      if (owner == null || owner.role !== "agent") return { kind: "unauthorized" };
      const count = await props.credentials.revokePhone({ deviceId: owner.deviceId, phoneKey });
      return { kind: "revoked", count };
    },
  };
}
