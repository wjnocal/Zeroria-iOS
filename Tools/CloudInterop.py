#!/usr/bin/env python3
"""Run the Android ledger and the documented WebDAV fixtures in a temporary JVM.

The Android checkout and SDK are read-only inputs. Pass a scratch directory,
never an account directory. No credentials, HTTP or device connection needed.
"""
import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

BRIDGE = r'''
package com.wjnocal.novelreader.sync;
import java.nio.file.*;
import java.util.*;
import org.json.*;
public class Bridge {
    static void check(boolean value) { if (!value) throw new AssertionError("state mismatch"); }
    public static void main(String[] args) throws Exception {
        JSONArray input = new JSONArray(Files.readString(Path.of(args[0])));
        List<JSONObject> events = new ArrayList<>();
        for(int i=0; i<input.length(); i++) events.add(input.getJSONObject(i));
        Collections.reverse(events);
        events.add(events.get(0));
        CloudLedger ledger = new CloudLedger(events);
        if(args.length==2) {
            JSONObject check = new JSONObject().put("size",ledger.books.size());
            for(String book : ledger.books.keySet()) {
                JSONObject b=ledger.books.get(book);
                check.put(book,b.optJSONObject("progress"));
            }
            Files.writeString(Path.of(args[1]),check.toString());
            return;
        }
        JSONObject source = ledger.books.values().iterator().next();
        check(source.getJSONObject("progress").getInt("currentPageStartOffset")==29);
        String device = "11111111-1111-4111-8111-111111111111";
        String apple = "33333333-3333-4333-8333-333333333333";
        ledger.apply(ledger.event(apple,"device",apple,new JSONObject().put("name","phone")));
        JSONArray chosen = new JSONArray().put(source.getString("id"));
        for (int i=2;i<=100;i++) {
            String id="book-"+i;
            JSONObject book=CloudLedger.copy(source).put("id",id).put("title","Sample "+i);
            book.remove("modified");
            book.getJSONObject("content").put("syncId",id).put("title","Sample "+i);
            book.getJSONObject("progress").remove("textAnchor");
            ledger.apply(ledger.event(device,"book",id,book));
            if (i<=3) chosen.put(id);
        }
        ledger.apply(ledger.event(device,"select",apple,new JSONObject().put("ids",chosen).put("on",true)));
        check(ledger.books.size()==100 && ledger.devices.get(apple).getJSONArray("ids").length()==3);
        check(CloudLedger.digest(new JSONObject().put("syncId","note-1").put("noteText","试读").put("updatedAt",42))
              .equals("51c86b170539bbb993ccd8f2473dce4a166e25af690e047b4464d859e298e455"));
        JSONObject fields=new JSONObject().put("noteText","段/落\n😀").put("color",-3);
        System.out.println(new JSONObject().put("events",new JSONArray(ledger.events)).put("digest",CloudLedger.digest(fields)));
    }
}
'''


def book_zip():
    body = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    path = "payload/chapters/00000/chapter.txt"
    metadata = dict(format=1, original="", cover="", chapters=[dict(index=0, title="第一章", path=path)])
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, value in [(path, body), ("book.json", json.dumps(metadata, separators=(",", ":"), ensure_ascii=False))]:
            item = zipfile.ZipInfo(name)
            item.create_system = 3
            archive.writestr(item, value.encode())
    raw = buffer.getvalue()
    assert len(raw) == 448 and hashlib.sha256(raw).hexdigest() == "c07d7cb15edad8732d0b0dc855105b148d58ea645b6742c2247864e145b53264"
    return base64.b64encode(raw).decode()


def run(options):
    sync = options.android / "app/src/main/java/com/wjnocal/novelreader/sync"
    doc = (options.android / "docs/webdav-v2.md").read_text()
    events = [obj for block in re.findall(r"^" + chr(96) * 3 + "json\n(.+?)\n" + chr(96) * 3, doc, re.M | re.S)
              if (obj := json.loads(block)).get("schema") == 2]
    assert len(events) == 3
    jdk = Path(os.getenv("JAVA_HOME", "/usr"))
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        for src in (options.sdk / "org/json").glob("*.java"):
            # SDK annotation types are unavailable to a desktop JVM.
            source = re.sub(r"^import (?:static )?(?:android|libcore)\..*;$", "", src.read_text(), flags=re.M)
            source = re.sub(r"@(?:NonNull|Nullable|UnsupportedAppUsage|SystemApi\(client = MODULE_LIBRARIES\))\s*", "", source)
            (root / src.name).write_text(source)
        (root / "Bridge.java").write_text(BRIDGE)
        (root / "vector.json").write_text(json.dumps(events, ensure_ascii=False))
        sources = [str(file) for file in root.glob("*.java")]
        sources += [str(sync / (name + ".java")) for name in ("CloudLedger", "CloudMerge")]
        subprocess.run([jdk / "bin/javac", "-encoding", "UTF-8", "-d", root, *sources], check=True)
        cmd = [jdk / "bin/java", "-cp", root, "com.wjnocal.novelreader.sync.Bridge"]
        if options.verify:
            subprocess.run([*cmd, options.verify, root / "state.json"], check=True)
            state = json.loads((root / "state.json").read_text())
            progress = state[events[1]["target"]]
            assert state["size"] == 100 and progress["currentPageStartOffset"] == options.offset
            print("Android accepted Apple events, books=100, display offset=", options.offset)
        else:
            output = subprocess.check_output([*cmd, root / "vector.json"])
            data = json.loads(output)
            data["zip"] = book_zip()
            assert len(data["events"]) == 104
            with options.output.open("x") as file:
                json.dump(data, file, ensure_ascii=False, separators=(",", ":"))
            print("Android exported 104 events with 100 books and 3 selected")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--android", required=True, type=Path)
    parser.add_argument("--sdk", required=True, type=Path, help="Android SDK sources/android-XX")
    parser.add_argument("--offset", type=int, default=43)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--output", type=Path)
    mode.add_argument("--verify", type=Path)
    run(parser.parse_args())
