import Foundation
import WebKit

struct HTMLSearchExtraction {
    var rows: [[String: String]]
    var pageURLs: [String]
}

struct HTMLChapterExtraction {
    var title: String
    var body: String
    var images: [String]
    var nextPageLinks: [(url: String, text: String)]
}

/// Uses WebKit's standards-compliant DOM and `querySelectorAll`, providing the
/// same CSS-selector capability that Android gets from Jsoup without a package.
@MainActor
final class HTMLDOMParser: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var isReady = false
    private var loadError: Error?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
    }

    func searchRows(
        html: String,
        baseURL: String,
        resultSelector: String,
        fields: [String: String],
        nextPageSelector: String
    ) async throws -> HTMLSearchExtraction {
        let value = try await run(
            operation: "search",
            html: html,
            baseURL: baseURL,
            options: ["result": resultSelector, "fields": fields, "nextPage": nextPageSelector]
        )
        let rows = value["rows"] as? [[String: String]] ?? []
        let urls = value["links"] as? [String] ?? []
        return HTMLSearchExtraction(rows: rows, pageURLs: urls)
    }

    func details(html: String, baseURL: String, fields: [String: String]) async throws -> [String: String] {
        let value = try await run(operation: "details", html: html, baseURL: baseURL, options: ["fields": fields])
        return value["values"] as? [String: String] ?? [:]
    }

    func links(
        html: String,
        baseURL: String,
        itemSelector: String,
        nextPageSelector: String,
        catalog: String = "",
        template: String = "",
        bookID: String = ""
    ) async throws -> (items: [OnlineChapterReference], pages: [String]) {
        let value = try await run(
            operation: "links",
            html: html,
            baseURL: baseURL,
            options: ["item": itemSelector, "nextPage": nextPageSelector, "catalog": catalog, "template": template, "bookID": bookID]
        )
        let items = (value["items"] as? [[String: String]] ?? []).compactMap { item -> OnlineChapterReference? in
            guard let title = item["title"], let url = item["url"], !title.isEmpty, !url.isEmpty else { return nil }
            return OnlineChapterReference(title: title, url: url)
        }
        return (items, value["links"] as? [String] ?? [])
    }

    func chapter(
        html: String,
        baseURL: String,
        rule: OnlineBookSource.ChapterRule
    ) async throws -> HTMLChapterExtraction {
        let options: [String: Any] = [
            "title": rule.title.orEmpty,
            "content": rule.content.orEmpty,
            "filterTag": rule.filterTag.orEmpty,
            "filterText": rule.filterText.orEmpty,
            "nextPage": rule.nextPage.orEmpty
        ]
        let value = try await run(operation: "chapter", html: html, baseURL: baseURL, options: options)
        let links = (value["next"] as? [[String: String]] ?? []).compactMap { item -> (String, String)? in
            guard let url = item["url"], !url.isEmpty else { return nil }
            return (url, item["text"] ?? "")
        }
        return HTMLChapterExtraction(
            title: value["title"] as? String ?? "",
            body: value["body"] as? String ?? "",
            images: value["images"] as? [String] ?? [],
            nextPageLinks: links
        )
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        loadError = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError = error
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadError = error
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        webView.loadHTMLString("<html></html>", baseURL: nil)
    }

    private func ensureReady() async throws {
        if isReady { return }
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !isReady {
            if let error = loadError {
                loadError = nil
                webView.loadHTMLString("<html></html>", baseURL: nil)
                throw error
            }
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func run(operation: String, html: String, baseURL: String, options: [String: Any]) async throws -> [String: Any] {
        try await ensureReady()
        let script = #"""
        const html = inputHTML || '';
        const baseURL = inputBaseURL || '';
        const operation = inputOperation || '';
        const options = inputOptions || {};
        const doc = new DOMParser().parseFromString(html, 'text/html');
        const base = doc.createElement('base'); base.href = baseURL; (doc.head || doc.documentElement).prepend(base);
        const clean = value => (value || '').replace(/\u00a0/g, ' ').replace(/\s+/g, ' ').trim();
        const selector = rule => clean(rule).split('@java:')[0].split('@js:')[0];
        const select = (scope, rule) => { try { const s=selector(rule); if(!s)return [];
          if(!s.includes(':contains('))return Array.from(scope.querySelectorAll(s));
          return s.split(',').flatMap(part=>{
            const needle=part.match(/:contains\(([^)]+)\)/);
            return Array.from(scope.querySelectorAll(part.replace(/:contains\([^)]+\)/g,''))).filter(el=>!needle||el.textContent.includes(needle[1]));
          }); } catch (_) { return []; } };
        const absolute = (element, attribute='href') => { const raw=element.getAttribute(attribute)||''; try { return raw ? new URL(raw, baseURL).href : ''; } catch (_) { return raw; } };
        const value = (scope, rule, preferText=true) => {
          const element=select(scope,rule)[0]; if(!element) return '';
          if(!preferText){ const href=absolute(element,'href'); if(href) return href; }
          const content=element.getAttribute('content'); if(content) return clean(content);
          return clean(element.textContent || '');
        };
        const pageLinks = rule => {
          if (rule === "//div[@class='onlypc']//div//a[not(text()='首页') and not(text()='上一页') and not(text()='下一页') and not(text()='尾页')]")
            return [...doc.querySelectorAll('div.onlypc div a')].filter(a=>!['首页','上一页','下一页','尾页'].includes(clean(a.textContent))).map(a=>absolute(a)).filter(Boolean);
          const out=[]; for(const e of select(doc,rule)){ const u=absolute(e,'href')||absolute(e,'value'); if(u&&!out.includes(u))out.push(u); } return out; };
        if(operation==='search'){
          const rows=[]; for(const scope of select(doc,options.result)){
            const row={}; for(const [key,rule] of Object.entries(options.fields||{})) row[key]=value(scope,rule,key!=='url');
            rows.push(row);
          }
          return {rows,links:pageLinks(options.nextPage)};
        }
        if(operation==='details'){
          const values={documentTitle:clean(doc.title)}; for(const [key,rule] of Object.entries(options.fields||{})) values[key]=value(doc,rule,true);
          return {values};
        }
        if(operation==='links'){
          let source=doc;
          if(options.catalog){
            source=select(doc,options.catalog).sort((a,b)=>b.children.length-a.children.length)[0]||doc;
            const css=Array.from(doc.querySelectorAll('style')).map(el=>el.textContent).join('');
            let first=0,last=0;
            for(const m of css.matchAll(/li:nth-(last-)?child\(\s*(\d+)\s*\)\s*\{\s*display\s*:\s*none/gi)){
              if(m[1])last=Math.max(last,+m[2]);else first=Math.max(first,+m[2]);
            }
            const rows=Array.from(source.children);
            rows.forEach((row,i)=>{if(i<first||i>=rows.length-last)row.remove()});
          }
          const anchors=select(source,options.item);
          const counts={};let key=options.bookID,best=0;
          for(const e of anchors){
            const match=(e.getAttribute('href')||'').match(/\/book[_/](\d+)\//);
            if(match){let n=counts[match[1]]=(counts[match[1]]||0)+1;if(n>best){best=n;key=match[1]}}
          }
          const items=[]; for(const e of anchors){
            const click=(e.getAttribute('onclick')||'').match(/read_tz\s*\(\s*['"]?(\d+)/);
            const url=click&&key&&options.template?options.template.replace('%s',key)+click[1]+'.html':absolute(e,'href');
            if(!/^https?:/i.test(url))continue; const title=clean(e.textContent); if(url&&title)items.push({url,title}); }
          return {items,links:pageLinks(options.nextPage)};
        }
        if(operation==='chapter'){
          const roots=select(doc,options.content); const container=doc.createElement('div'); for(const root of roots)container.append(root.cloneNode(true));
          if(options.content.endsWith('@java:writelnBase64')){
            const sections=[];
            for(const e of container.querySelectorAll('script')){
              for(const m of e.textContent.matchAll(/\bwriteln\s*\([^'";\r\n]*['"]([A-Za-z0-9+/_=-]+)['"]/g)){
                sections.push(new TextDecoder().decode(Uint8Array.from(atob(m[1].replace(/-/g,'+').replace(/_/g,'/')),c=>c.charCodeAt(0))));
              }
            }
            container.innerHTML=sections.join('<br>');
          }
          for(const e of select(container,options.filterTag))e.remove();
          let transformed=container.innerHTML;
          if((options.content||'').includes('base64.decode')||transformed.includes('document.writeln')){
            transformed=transformed.replace(/<script[^>]*>\s*document\.writeln\(qsbs\.bb\(['\"]([^'\"]+)['\"]\)\);?\s*<\/script>/gis,(_,encoded)=>{try{return new TextDecoder().decode(Uint8Array.from(atob(encoded),c=>c.charCodeAt(0)))}catch(_){return encoded}});
            transformed=transformed.replace(/document\.writeln\(qsbs\.bb\(['\"]([^'\"]+)['\"]\)\);?/gis,(_,encoded)=>{try{return new TextDecoder().decode(Uint8Array.from(atob(encoded),c=>c.charCodeAt(0)))}catch(_){return encoded}});
          }
          if((options.content||'').includes('data-id')){
            const temp=new DOMParser().parseFromString('<div id="r">'+transformed+'</div>','text/html');
            const blocks=Array.from(temp.querySelectorAll('dd[data-id]')).sort((a,b)=>Number(a.dataset.id)-Number(b.dataset.id));
            if(blocks.length)transformed=blocks.map(e=>e.innerHTML).join('');
          }
          const bodyDoc=new DOMParser().parseFromString('<div id="root">'+transformed+'</div>','text/html'); const root=bodyDoc.querySelector('#root');
          root.querySelectorAll('script,style,noscript').forEach(e=>e.remove());
          const images=[];
          root.querySelectorAll('img').forEach(e=>{
            const link=absolute(e,'data-original')||absolute(e,'data-src')||absolute(e,'src');
            if(!link.startsWith('https://') || images.length>=24){ e.remove();return; }
            images.push(link);e.replaceWith(bodyDoc.createTextNode('\n\uFFFC\n'));
          });
          root.querySelectorAll('br').forEach(e=>e.replaceWith(bodyDoc.createTextNode('\n')));
          root.querySelectorAll('p,div,dd,li,section,article').forEach(e=>e.append(bodyDoc.createTextNode('\n')));
          let body=(root.textContent||'').replace(/\r/g,'');
          try{if(options.filterText)body=body.replace(new RegExp(options.filterText,'gis'),'')}catch(_){}
          body=body.split(/\n+/).map(clean).filter(Boolean).join('\n\n');
          let next=[]; const explicit=select(doc,options.nextPage);
          const candidates=explicit.length?explicit:Array.from(doc.querySelectorAll('a[href]')).filter(e=>{const t=clean(e.textContent);return (t.includes('下一页')||t.includes('继续阅读'))&&!t.includes('下一章')});
          for(const e of candidates){const url=absolute(e,'href')||absolute(e,'value');if(url)next.push({url,text:clean(e.textContent)})}
          return {title:value(doc,options.title,true),body,next,images};
        }
        return {};
        """#
        let result = try await webView.callAsyncJavaScript(
            script,
            arguments: ["inputHTML": html, "inputBaseURL": baseURL, "inputOperation": operation, "inputOptions": options],
            in: nil,
            contentWorld: .defaultClient
        )
        guard let dictionary = result as? [String: Any] else {
            throw OnlineBookError.unsupportedPage("DOM 返回值不正确")
        }
        return dictionary
    }
}
