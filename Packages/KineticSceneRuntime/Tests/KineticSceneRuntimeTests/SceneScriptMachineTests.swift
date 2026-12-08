import XCTest
import Metal
@testable import KineticSceneRuntime

final class SceneScriptMachineTests: XCTestCase {
    private func vm(_ source: String, properties: [String:Any] = [:], limits: SceneLimits = .init()) throws -> SceneScriptMachine {
        let data = try JSONSerialization.data(withJSONObject:["objects":[["id":1,"text":["value":"start","script":source,"scriptproperties":properties]]]])
        let scene = try SceneFile.read(data,limits:limits)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let resolver = try SceneAssetResolver(root:root,limits:limits)
        return try XCTUnwrap(SceneScriptMachine.prepare(scene:scene,ordered:scene.objects,assets:.init(device:try XCTUnwrap(MTLCreateSystemDefaultDevice()),resolver:resolver)))
    }
    func testStatePropertiesAndSceneLayerChanges() throws {
        let machine = try vm("""
        var ticks=0;
        var title="";
        export function applyUserProperties(v){title=v.title;}
        export function update(value){
            ticks+=1;
            thisLayer.origin=new Vec3(engine.canvasSize,0);
            return title+":"+scriptProperties.suffix+":"+ticks;
        }
        """,properties:["suffix":"ok"])
        var inputs = SceneFrameInputs(time:0,pointer:.zero,properties:["title":.string("A")])
        let first = try machine.frame(inputs:inputs,canvas:CGSize(width:32,height:16),media:.init())
        XCTAssertEqual(first.values["1.text"],.string("A:ok:1"))
        XCTAssertEqual(first.values["1.origin"],.array([.number(32),.number(16),.number(0)]))
        inputs.time=2; inputs.properties["title"] = .string("B")
        let next = try machine.frame(inputs:inputs,canvas:CGSize(width:32,height:16),media:.init())
        XCTAssertEqual(next.values["1.text"],.string("B:ok:2"))
    }
    func testARunawayScriptIsSwitchedOffAndTheSceneGoesOn() throws {
        let inputs = SceneFrameInputs(time:0,pointer:.zero,properties:[:])
        let machine = try vm("let n=0; export function update(){ if (++n > 1) { while(true){} } return 'frame '+n; }")
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:CGSize(width:16,height:16),media:.init()).values["1.text"],.string("frame 1"))
        let start = Date()
        let stopped = try machine.frame(inputs:inputs,canvas:CGSize(width:16,height:16),media:.init())
        XCTAssertLessThan(Date().timeIntervalSince(start),1)
        XCTAssertEqual(stopped.values["1.text"],.string("frame 1"),"the frame keeps the last values")
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:CGSize(width:16,height:16),media:.init()).values["1.text"],.string("frame 1"))
        XCTAssertEqual(machine.failures.map(\.alive),[false])
    }

    func testARunawayPromiseCallbackStopsTheScriptsNotTheScene() throws {
        let machine = try vm("let n=0; export function update(){ n++; if (n === 2) Promise.resolve().then(() => { while(true){} }); return 'frame '+n; }")
        let inputs = SceneFrameInputs(time:0,pointer:.zero,properties:[:])
        let canvas = CGSize(width:16,height:16)
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:.init()).values["1.text"],.string("frame 1"))
        // The callback runs once the frame's call is over and is stopped there; the scene goes on with what the scripts set.
        _ = try machine.frame(inputs:inputs,canvas:canvas,media:.init())
        let after = try machine.frame(inputs:inputs,canvas:canvas,media:.init()).values["1.text"]
        XCTAssertNotNil(after)
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:.init()).values["1.text"],after)
        XCTAssertEqual(machine.failures.map(\.alive),[false])
    }

    func testModernSyntaxRunsAsWritten() throws {
        let machine = try vm("""
        'use strict';
        import * as WEMath from 'WEMath';
        class Counter { #n = 0; next() { return ++this.#n; } }
        const counter = new Counter();
        export function update(value) {
            const parts = [...'ab'].map((c, i) => `${c}${i}`);
            let total = 0;
            for (const n of [1, 2, 3]) { if (n === 2) continue; total += n; }
            try { null.x; } catch { total += 10; }
            return `${parts.join('-')}:${total}:${counter.next()}:${WEMath.mix(0, 4, 0.5)}:${(5 & 3) | 8}`;
        }
        """)
        let inputs = SceneFrameInputs(time:0,pointer:.zero,properties:[:])
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:CGSize(width:16,height:16),media:.init()).values["1.text"],.string("a0-b1:14:1:2:9"))
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:CGSize(width:16,height:16),media:.init()).values["1.text"],.string("a0-b1:14:2:2:9"))
        XCTAssertEqual(machine.failures,[])
    }

    func testAFailingHookLosesOnlyItsCall() throws {
        let machine = try vm("let n=0; export function update(value){ n++; if (n === 2) throw new Error('once'); return 'n'+n; }")
        let inputs = SceneFrameInputs(time:0,pointer:.zero,properties:[:])
        let canvas = CGSize(width:16,height:16)
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:.init()).values["1.text"],.string("n1"))
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:.init()).values["1.text"],.string("n1"))
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:.init()).values["1.text"],.string("n3"))
    }

    func testAudioAverageAndMediaEventsReachScripts() throws {
        let machine = try vm("""
        let audio, title = '-', state = -1, timeline = '';
        export function mediaPropertiesChanged(e) { title = e.title; }
        export function mediaPlaybackChanged(e) { state = e.state; }
        export function mediaTimelineChanged(e) { timeline = e.position + '/' + e.duration; }
        export function update() {
            if (!audio) audio = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16);
            return [audio.average.length, audio.average[0].toFixed(2), title, state === MediaPlaybackEvent.PLAYBACK_PLAYING, timeline].join('|');
        }
        """)
        var inputs = SceneFrameInputs(time:0,pointer:.zero,properties:[:])
        inputs.spectrum = try SceneAudioSpectrum(left:.init(repeating:1,count:64),right:.init(repeating:0.5,count:64))
        let canvas = CGSize(width:16,height:16)
        var media = SceneExternalInputs.Media(playing:true,title:"Song",duration:100.4,position:20.7)
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:media).values["1.text"],.string("16|0.75|Song|true|20/100"))
        media = .init()
        XCTAssertEqual(try machine.frame(inputs:inputs,canvas:canvas,media:media).values["1.text"],.string("16|0.75||false|20/100"))
    }
}
