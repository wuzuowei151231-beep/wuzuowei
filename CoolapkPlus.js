// 酷安去广告Plus - 基于抓包编写
(function () {
  var url = ($request && $request.url) || "";
  var body = ($response && $response.body) || "";
  if (!body || body[0] !== "{") { $done({}); return; }
  var j; try { j = JSON.parse(body); } catch (e) { $done({}); return; }
  if (Array.isArray(j.data)) {
    if (url.indexOf("/account/loadConfig") >= 0) {
      // 我的页下方模块全部移除（常见问题/关注话题/常去/浏览历史/收藏单/问答）
      j.data = [];
    } else if (url.indexOf("/main/init") >= 0) {
      j.data = j.data.filter(function (item) {
        if ([944, 945, 6390].indexOf(item.entityId) >= 0) return false; // 热门搜索/开屏广告/首页Tab配置
        if (item.title === "数码" || item.title === "发现") return false; // 底部导航只留首页和我的
        return true;
      });
    } else {
      j.data.forEach(function (item) {
        if (item.entityTemplate === "verticalColumnsFullPageCard" && Array.isArray(item.entities)) {
          item.entities = item.entities.filter(function (e) { return ["推荐", "热门", "我的关注"].indexOf(e.title) >= 0; });
        }
      });
      j.data = j.data.filter(function (item) {
        if (item.entityTemplate === "sponsorCard") return false;
        if ([8639, 29349, 33006, 32557].indexOf(item.entityId) >= 0) return false;
        if (item.title && (item.title.indexOf("值得买") >= 0 || item.title.indexOf("红包") >= 0 || item.title === "精选配件" || item.title === "酷安热搜")) return false;
        return true;
      });
    }
  } else if (j.data && typeof j.data === "object") {
    ["detailSponsorCard", "include_goods", "include_goods_ids"].forEach(function (k) { if (j.data[k]) j.data[k] = []; });
    if (Array.isArray(j.data.hotReplyRows)) j.data.hotReplyRows = j.data.hotReplyRows.filter(function (i) { return i && i.id; });
    if (Array.isArray(j.data.topReplyRows)) j.data.topReplyRows = j.data.topReplyRows.filter(function (i) { return i && i.id; });
  }
  $done({ body: JSON.stringify(j) });
})();
