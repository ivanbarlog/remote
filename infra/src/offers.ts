import type { ActionTokensClient } from "@beesolve/action-tokens/sdk";
import {
  ExpiredTokenError,
  TokenAlreadyUsedUpError,
  TokenDoesNotExistError,
  TokenInvalidError,
  TokenThrottledError,
} from "@beesolve/action-tokens/model";
import { OfferThrottled, type OfferStore } from "./pairing";

const action = "pair";

/**
 * Offers in `@beesolve/action-tokens`: owner = device id (one live offer per device), value = SHA-256 of the
 * redeem key, one use. `take` looks the offer up by value through the action-tokens index and drains it.
 */
export function actionTokenOffers(tokens: ActionTokensClient): OfferStore {
  return {
    create: async ({ deviceId, redeemKeyHash, expiresAt, throttleSeconds }) => {
      try {
        await tokens.createNewWithThrottling({
          owner: deviceId,
          action,
          value: redeemKeyHash,
          remainingUses: 1,
          expiresAt,
          data: undefined,
          overwrite: true,
          throttle: { id: deviceId, windowSeconds: throttleSeconds },
        });
      } catch (error) {
        if (error instanceof TokenThrottledError) throw new OfferThrottled();
        throw error;
      }
    },
    take: async (redeemKeyHash) => {
      try {
        const used = await tokens.use({ owner: undefined, action, value: redeemKeyHash, drainWhenValid: true });
        return used.owner;
      } catch (error) {
        if (
          error instanceof TokenDoesNotExistError ||
          error instanceof ExpiredTokenError ||
          error instanceof TokenAlreadyUsedUpError ||
          error instanceof TokenInvalidError
        ) {
          return null;
        }
        throw error;
      }
    },
  };
}
