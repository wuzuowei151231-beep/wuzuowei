// 飞猪我的页精细清理：删会员中心/借钱钱包/超值福利，保留订单与工具
(function () {
  var body = $response.body;
  if (!body) { $done({}); return; }
  var obj;
  try { obj = JSON.parse(body); } catch (e) { $done({}); return; }
  var nd = obj && obj.data && obj.data.newData;
  if (nd) {
    delete nd.coupon365;
    delete nd.couponInfo;
    delete nd.myWallet;
    delete nd.memberInfo;
    delete nd.h5IframeCards;
    if (Array.isArray(nd.sectionList)) nd.sectionList = nd.sectionList.filter(function(s){ var x=JSON.stringify(s); return x.indexOf('省钱卡')<0 && x.indexOf('会员中心')<0; });
    if (nd.memberInfoV4) { delete nd.memberInfoV4.memberInfoModule; delete nd.memberInfoV4.levelRightBlock; }
  }
  $done({ body: JSON.stringify(obj) });
})();
