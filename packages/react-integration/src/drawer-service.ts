import type { DrawerReasonCode, DrawerResult, OpenDrawerRequest } from '@apollo/bridge-contract';
import type { ApolloDesktopBridge } from '@apollo/bridge-client';

export interface HardwareActionGrantProvider {
  requestDrawerGrant(reasonCode: DrawerReasonCode, context: { cashSessionId: string; relatedEntityId?: string }): Promise<OpenDrawerRequest>;
}

export class CashDrawerService {
  constructor(
    private readonly bridge: ApolloDesktopBridge,
    private readonly grants?: HardwareActionGrantProvider,
    private readonly idFactory: () => string = () => crypto.randomUUID(),
  ) {}

  async openAuthorized(reasonCode: DrawerReasonCode, context: { cashSessionId: string; relatedEntityId?: string }): Promise<DrawerResult> {
    const capabilities = await this.bridge.getCapabilities();
    if (!capabilities.capabilities.cashDrawer) throw new Error(`Cash drawer is unavailable on ${capabilities.platform}.`);
    if (!this.grants) throw new Error('A backend hardware grant provider is required.');
    const grant = await this.grants.requestDrawerGrant(reasonCode, context);
    if (grant.reasonCode !== reasonCode) throw new Error('Backend hardware grant reason does not match the requested action.');
    return this.bridge.openDrawer(grant);
  }

  async openDiagnostic(): Promise<DrawerResult> {
    const capabilities = await this.bridge.getCapabilities();
    if (!capabilities.capabilities.cashDrawer) throw new Error(`Cash drawer is unavailable on ${capabilities.platform}.`);
    return this.bridge.openDrawer({
      actionId: this.idFactory(),
      authorizationGrant: 'apollo-debug-local-opt-in',
      reasonCode: 'supervisor_override',
    });
  }
}
