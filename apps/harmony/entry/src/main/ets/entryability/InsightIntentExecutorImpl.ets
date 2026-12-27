import { application, common, insightIntent, InsightIntentExecutor } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import {
  executeBackgroundIntent,
  getBoundIntentContext,
  IntentExecutionOutcome,
  routeForIntent
} from '../data/IntentsBridge'
import { openWidgetDb, refreshAllForms } from '../data/WidgetBridge'

const DB_CHANGED_EVENT = 'jotfinchChanged'

function makeMessage(message: string): Record<string, Object> {
  const result: Record<string, Object> = {}
  result['message'] = message
  return result
}

function hasLoadedPage(pageLoader: window.WindowStage): boolean {
  try {
    const win = pageLoader.getMainWindowSync()
    const state = win.getUIContext().getRouter().getState()
    return !!state.name
  } catch (_) {
    return false
  }
}

async function resolveRuntimeContext(): Promise<common.Context> {
  const bound = getBoundIntentContext()
  if (bound) return bound
  let appCtx: common.ApplicationContext
  try {
    appCtx = application.getApplicationContext()
  } catch (_) {
    throw new Error('无法获取应用上下文')
  }
  try {
    return await application.createModuleContext(appCtx, 'entry')
  } catch (_) {
    return appCtx
  }
}

export default class InsightIntentExecutorImpl extends InsightIntentExecutor {
  async onExecuteInUIAbilityForegroundMode(name: string, param: Record<string, Object>,
    pageLoader: window.WindowStage): Promise<insightIntent.ExecuteResult> {
    const route = routeForIntent(name, param)
    if (!route) {
      return {
        code: -1,
        result: makeMessage('不支持的意图或参数无效')
      }
    }

    AppStorage.setOrCreate('cardRoute', JSON.stringify(route))

    if (!hasLoadedPage(pageLoader)) {
      try {
        await pageLoader.loadContent('pages/Index')
      } catch (_) {
        return {
          code: -2,
          result: makeMessage('加载页面失败')
        }
      }
    }

    const result: Record<string, Object> = {}
    result['message'] = '意图执行成功'
    result['action'] = route.action
    return {
      code: 0,
      result: result
    }
  }

  async onExecuteInUIAbilityBackgroundMode(name: string,
    param: Record<string, Object>): Promise<insightIntent.ExecuteResult> {
    try {
      const ctx = await resolveRuntimeContext()
      const db = await openWidgetDb(ctx)
      const outcome: IntentExecutionOutcome = executeBackgroundIntent(db, name, param)
      if (outcome.code === 0) {
        await refreshAllForms(ctx, db)
        try {
          db.emit(DB_CHANGED_EVENT)
        } catch (_) { /* Best-effort foreground UI refresh signal. */ }
      }
      return {
        code: outcome.code,
        result: outcome.result
      }
    } catch (_) {
      return {
        code: -1,
        result: makeMessage('后台意图执行失败')
      }
    }
  }
}
