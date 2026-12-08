// UIAbilityContextWrapper：用于在AppStorageV2中存储UIAbilityContext

import { common } from '@kit.AbilityKit';

@ObservedV2
export class UIAbilityContextWrapper {
  private static contextsByWindowName: Map<string, common.UIAbilityContext> = new Map();
  private static lastContext: common.UIAbilityContext | undefined = undefined;

  @Trace
  public context: common.UIAbilityContext | undefined;

  constructor(context?: common.UIAbilityContext) {
    this.context = context;
    if (context) {
      UIAbilityContextWrapper.lastContext = context;
    }
  }

  public static create(context: common.UIAbilityContext): UIAbilityContextWrapper {
    return new UIAbilityContextWrapper(context);
  }

  public static empty(): UIAbilityContextWrapper {
    return new UIAbilityContextWrapper();
  }

  public static registerWindow(windowName: string, context: common.UIAbilityContext): void {
    const normalizedName = windowName.trim();
    if (normalizedName.length > 0) {
      UIAbilityContextWrapper.contextsByWindowName.set(normalizedName, context);
    }
    UIAbilityContextWrapper.lastContext = context;
  }

  public static unregisterWindow(windowName: string, context: common.UIAbilityContext): void {
    const normalizedName = windowName.trim();
    if (normalizedName.length > 0 && UIAbilityContextWrapper.contextsByWindowName.get(normalizedName) === context) {
      UIAbilityContextWrapper.contextsByWindowName.delete(normalizedName);
    }
    if (UIAbilityContextWrapper.lastContext === context) {
      UIAbilityContextWrapper.lastContext = undefined;
      UIAbilityContextWrapper.contextsByWindowName.forEach((registeredContext: common.UIAbilityContext): void => {
        UIAbilityContextWrapper.lastContext = registeredContext;
      });
    }
  }

  public static getCurrentContext(windowName?: string): common.UIAbilityContext | undefined {
    const normalizedName = windowName?.trim() ?? '';
    if (normalizedName.length > 0) {
      return UIAbilityContextWrapper.contextsByWindowName.get(normalizedName);
    }
    return UIAbilityContextWrapper.lastContext;
  }
}
