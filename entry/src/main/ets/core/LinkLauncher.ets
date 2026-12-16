/**
 * 外部链接打开（F12 起用）：用系统「查看数据」want 交给默认浏览器。
 *
 * 说明：本工程此前没有任何开链接能力（F07 网页卡"点击打开"实际未实现外部跳转），
 * 内联键盘的 url 按钮必须真能打开，这里做一个最小公共实现。
 * 失败（无匹配应用/被拒）由调用方 toast 兜底，不抛出。
 */
import { common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN: number = 0x0012;
const TAG: string = 'LinkLauncher';

export class LinkLauncher {
  static open(context: common.UIAbilityContext, url: string): void {
    if (url.length === 0) {
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    };
    context.startAbility(want).then((): void => {
      hilog.info(LOG_DOMAIN, TAG, 'open ok len=%{public}d', url.length);
    }).catch((err: BusinessError): void => {
      hilog.warn(LOG_DOMAIN, TAG, 'open failed code=%{public}d msg=%{public}s', err.code, err.message);
    });
  }
}
