// 百度地图去广告Plus - 基于抓包数据结构编写
(function () {
  var url = ($request && $request.url) || "";
  var body = ($response && $response.body) || "";
  if (!body || body[0] !== "{") { $done({}); return; }
  var j;
  try { j = JSON.parse(body); } catch (e) { $done({}); return; }
  var changed = false;
  var BAD_KEYS = ["finance","gold","gold_coin_card","shop","recommend_car","charge_station","gas_station","new_user_entrance","new_user_act","corner_marks","voice_card","sport_card","street_view_card","footPrint","interaction","oil_price","parking","truck","skin","caricon","sport","sports","sport_data"];
  var BAD_TEXT = /天天领钱|借钱|出行保|热门活动|领券|油补|新车门店|车主服务|年度报告|抢\d+元券|一键打车|优惠租车|调价补贴|签到领现金|宝箱赚钱|领餐补|优惠购车|一路向暖|百度运动|开始运动|暂无运动数据/;
  function clean(node) {
    if (Array.isArray(node)) {
      for (var i = node.length - 1; i >= 0; i--) {
        var item = node[i];
        var s = "";
        try { s = JSON.stringify(item); } catch (e) {}
        if (s && s.length < 4000 && BAD_TEXT.test(s) && !/加油站|营业|地址/.test(s.slice(0,200))) { node.splice(i,1); changed = true; }
        else clean(item);
      }
    } else if (node && typeof node === "object") {
      Object.keys(node).forEach(function (k) {
        if (BAD_KEYS.indexOf(k) >= 0 && node[k] && typeof node[k] === "object" && Object.keys(node[k]).length) { node[k] = Array.isArray(node[k]) ? [] : {}; changed = true; }
        else if (/^(ad|ads|advert|banner|popup|floatball|noticebar)$/i.test(k) && node[k]) { node[k] = Array.isArray(node[k]) ? [] : {}; changed = true; }
        else clean(node[k]);
      });
    }
  }
  if (j.ads && Array.isArray(j.ads.content) && j.ads.content.length) { j.ads.content = []; changed = true; }
  if (j.content && Array.isArray(j.content.multi_data) && j.content.multi_data.length) { j.content.multi_data = []; changed = true; }
  if (j.data && typeof j.data === "object") {
    if (Array.isArray(j.data.card_list) && j.data.card_list.length) { j.data.card_list = []; changed = true; }
    if (Array.isArray(j.data.flow_list) && j.data.flow_list.length) { j.data.flow_list = []; j.data.has_more = 0; changed = true; }
    if (j.data.posts && Array.isArray(j.data.posts.content) && j.data.posts.content.length) { j.data.posts.content = []; changed = true; }
    if (j.data.themes && Array.isArray(j.data.themes.content) && j.data.themes.content.length) { j.data.themes.content = []; changed = true; }
  }
  if(j.data){j.data.sport_card=null; changed=true;} clean(j);
  if (changed) $done({ body: JSON.stringify(j) }); else $done({});
})();
