import AppKit
import CoreServices
import CryptoKit
import Foundation
import Network
import Security
import os

/// The browser's own signed-in session can access its page and cookies. This boundary protects
/// the vault's keys and handover identities; it does not turn a shared browser into an isolated OS user.
public enum VaultBrowser {
    /// AppleScript runs on the main thread, and AppKit gives the main thread only when this app's launch ends. The
    /// worker's socket opens before that launch (`FleetVaultMain`), because macOS can hold it for hours: after a macOS
    /// update on 4 November 2026, Setup Assistant held a Mac Studio's session for more than five hours, and the agents
    /// got no answer. Until the launch ends, browser work is refused at once: it keeps no later job of the queue
    /// waiting, and it fills no page hours after its request.
    public static func launchEnded() { launch.withLock { $0 = .ended } }
    /// The app's launch: it only ends, and never starts again.
    enum Launch: Sendable { case running, ended }
    private static let launch = OSAllocatedUnfairLock(initialState: Launch.running)
    private static var launched: Bool { launch.withLock { $0 == .ended } }

    /// The only way of the browser's work to the main thread: refused at once before the launch ended.
    static func onMainThread<T: Sendable>(_ work: @MainActor @Sendable () throws -> T) async throws -> T {
        guard launched else { throw VaultFailure.vaultStarting }
        return try await MainActor.run(body: work)
    }

    static func jsonString(_ text: String) throws -> String {
        String(data: try JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), encoding: .utf8)!
    }

    /// The start of each script, inside its function: the only way of the scripts to the page. A page's markup can
    /// shadow a member of a form or of the document by a name, with no script, so a strict CSP does not stop it:
    /// `<input name="action">` makes `form.action` that field, and the check of the action then passed and the submit
    /// sent the user name and the password to the form's real action on another site; `<input name="requestSubmit">`
    /// stopped the fill after the password was typed; `<img name="querySelector">` broke `document.querySelector`. A
    /// member of a prototype is out of the markup's reach. `read` is a member that a prototype's getter gives, `$` one
    /// element of the document or of a form, `$$` all of them in the document, `form` the form of a field (none for an
    /// element that is no HTML field, such as an `input` inside `<svg>`), `own` the first of a form's own fields that a
    /// selector finds (its `elements`: also a field outside it that `form=` gives to it, and not one inside it that
    /// `form=` gives to another form), `away` whether the form's own action (its getter gives the resolved address)
    /// leaves the page's origin, `post` a GET form made a POST form (true when it was a GET form), `closes` whether a
    /// dialog submit of a form closes a dialog (the nearest HTML dialog around it is open), `valid` whether each field
    /// of a form that the browser checks is valid, `send` the form's submit and the wipe of its secret's field after
    /// it (false when nothing went: a field of a form that checks its fields was not valid, no submit event came, the
    /// submit threw, or the vault held it), `set` a field's value with the events that a page's framework listens to
    /// (and no submit event of any form while those run), `secret` the same for a password or a code, and `wipe` its
    /// field's value away again.
    ///
    /// `secret` types only into a field that keeps its value out of the markup and its CSS (`fits`: text, tel,
    /// password, number; a hidden field or a checkbox keeps it in its `value` attribute, where a selector reads it
    /// whole), and answers false for any other. Before it types, the field loses each attribute that judges a value
    /// that a script types (`pattern`, `min`, `max`, `step`; `dir` for `:dir()`), and gets inline important styles that
    /// keep its size and its glyphs out of the value: with one of these, the page's CSS learnt a bit of the secret at
    /// each fill (`:invalid`, `:out-of-range`, a font for each character, `field-sizing:content` with a container
    /// query), by a request to another site. A shadow root's `::slotted` rule with `!important` beats an inline
    /// important style, also in a closed shadow root, and it can wait for a state of the field. So `secret` makes the
    /// field `readonly` first, which has no validity (`:valid`, `:user-valid`, which the submit itself sets, and their
    /// opposites never match it), and then reads its computed style with a throwaway value in it (set with no event,
    /// and taken out again), so that the states that a value gives (`:not(:placeholder-shown)`) are in the look too. It
    /// answers false when the field's size or its glyphs are not the ones that it set, or when a transition or an
    /// animation is left on it (a delayed transition shows the old size in the look); an empty computed value is a
    /// property that the browser does not know. `wipe` takes `readonly` away again once the field is empty, and so does
    /// a refusal.
    ///
    /// A GET form puts its fields into the address, where the tab's history keeps them and the next page sends them in
    /// its Referer. Many login forms have no method and a handler of the page that sends them with `fetch`, and some
    /// handlers send a GET form into the address themselves (Next.js's `Form`, Turbo) or stop the submit and send the
    /// form later with `submit()`, which fires no event; a code page's own script sends the form when a field's input
    /// or change event says that the code is complete, and the vault's typing fires those, also by a click on the
    /// form's first submit button, whose `formaction` and `formmethod` (of the markup) win over the form's own. So
    /// `set` cancels each submit event while its own input and change events run, and the fill and the code make a
    /// GET form a POST form (`post`) before they type into it, for each send of it after that too: `post` also makes a
    /// GET `formmethod` of the form's buttons POST and takes away a `formaction` that leaves the origin, so that no
    /// later click (of a page's handler, or of the agent) sends the form elsewhere. It reads every `button` and `input`
    /// of the document whose form is that form: the form's `elements` leave out an image button. `send`
    /// submits it with a hidden submit button of its own (`formmethod=post`, which Next.js's `Form` leaves to the
    /// browser and Turbo sends by POST), and holds that submit when no handler of the page took it: its listener on
    /// the window comes after the page's own. A second one, of the capture phase, sees whether a
    /// submit event came at all. A submit that throws (a page's script broke `requestSubmit`) sent nothing either. Both
    /// listeners go when the submit ends, and so does the button. A form that checks its fields (no `novalidate`) and
    /// that has a field that is not valid sends no submit event, and `send` does not submit it at all: there
    /// `requestSubmit` focuses that field and lays the page out while the secret is in its field, and a shadow root's
    /// rule on `:host(:focus-within)` (a required checkbox that the shadow root slots too) gave a slotted code field
    /// the page's fonts for its digits. `valid` gives the same answer with no event: it reads each field's
    /// `willValidate` and `validity.valid` through the getters, as `checkValidity` fires `invalid` at each field that
    /// is not valid, and a listener of the page's own that focuses that field gave the same focus. It does not see the
    /// validity of a form-associated custom element, which keeps it in its own `ElementInternals`, or of an image
    /// button, which the form's `elements` leave out: only a page's script makes either one not valid.
    ///
    /// A page that went away keeps its fields in the tab's history: Back gives the login page again from the
    /// back/forward cache with the secret in its field, and a code page also from the form state of a reload, where one
    /// click on a button of the markup (`formmethod=get`, or a cover over the whole page) sends it into the address. So
    /// `send` wipes the secret's field at once when nothing went or when the browser itself sent the form (its body is
    /// built by then), and when the page goes when a handler of the page took the submit, or for a dialog form, whose
    /// page reads the fields when it closes: a `pagehide` listener of one use, the only one of the vault that stays. A
    /// dialog form closes the nearest HTML dialog around it, also past a MathML or SVG element named `dialog`, when
    /// that dialog is open (`closes`, read before the submit, which closes it); with none around it, or with one that
    /// is not open, it sends nothing and closes nothing: nothing went.
    ///
    /// With a DevTools connection the vault uses its own world in the top frame. Apple Events run in the
    /// page's world, where page scripts can replace prototypes. Both paths trust the login's origin and check
    /// the form action. Markup can give the first password field to another form of the page (`form=`, or a form of its own
    /// before the login form), and that form's own handler can still put its fields anywhere on the origin, also into
    /// the address when it reads neither the method nor the submitter. (A secret's field inside its own form, by
    /// `closest('form')`, would refuse the `form=` case, and also the legacy pages whose form does not hold its fields,
    /// such as a `<form>` around rows of a `<table>`.) A page's own listener of the capture phase on the window that
    /// stops the submit event before the vault's sees it gives `not-sent` although the page sent the form itself, and a
    /// handler that sends the form again later with `requestSubmit(event.submitter)` finds the vault's button gone and
    /// sends nothing: both are refusals, not leaks. A single-page app that changes its route with `pushState` fires no
    /// `pagehide`: when it keeps the login view out of the document while it hides it (a kept-alive view), the check
    /// does not find the field, and Back can show the view again with the secret in it. A page's own script that calls
    /// `submit()` while the vault types (it fires no event), or that sends the form later (a timer after the vault's
    /// events), sends what its fields hold then: by POST to its form's own action, or, through a button that a page's
    /// script added after the fill, where that button says. For a field that a shadow root slots, while the secret
    /// stays in the page (a handler of the page took the submit, or a dialog form), a `::slotted` rule whose condition
    /// comes true after the look still beats the inline styles, also when no script of the page changes anything: a
    /// container query that matches only after an animation, a transition or a late image resizes its container,
    /// `:target` (a meta refresh to the field's id), or `:hover` of the pointer; and so does a state that the page's
    /// own script changes: the focus, a class, or `readonly` taken away again (a framework's `readOnly` prop), which
    /// gives back `:valid` and `:user-valid`. It can then give the password's length, or a code's digits. Only a wipe
    /// at once, also when a handler of the page took the submit, would close this, and it would break the pages that
    /// read the field later.
    static let dom = "const D=Document.prototype,E=Element.prototype,F=HTMLFormElement.prototype," +
        "I=HTMLInputElement.prototype,N=Node.prototype,T=EventTarget.prototype,V=Event.prototype;" +
        "const read=(P,n,o)=>Object.getOwnPropertyDescriptor(P,n).get.call(o)," +
        "$=(n,s)=>(n===document?D:E).querySelector.call(n,s),$$=s=>D.querySelectorAll.call(document,s)," +
        "form=e=>e instanceof HTMLInputElement?read(I,'form',e):null," +
        "own=(f,s)=>{const c=read(F,'elements',f);" +
        "for(let i=0;i<c.length;i++)if(E.matches.call(c[i],s))return c[i];" +
        "return null}," +
        "away=f=>{try{return new URL(read(F,'action',f)).origin!==location.origin}catch(x){return true}}," +
        "post=f=>{const g=read(F,'method',f)==='get';if(g)E.setAttribute.call(f,'method','post');const c=$$('button,input');" +
        "for(let i=0;i<c.length;i++){const b=c[i],P=b instanceof HTMLButtonElement?HTMLButtonElement.prototype:" +
        "b instanceof HTMLInputElement?I:null;if(!P||read(P,'form',b)!==f)continue;" +
        "if(E.hasAttribute.call(b,'formmethod')&&read(P,'formMethod',b)==='get')E.setAttribute.call(b,'formmethod','post');" +
        "if(E.hasAttribute.call(b,'formaction')){let o=null;try{o=new URL(read(P,'formAction',b)).origin}catch(x){}" +
        "if(o!==location.origin)E.removeAttribute.call(b,'formaction')}}return g}," +
        "closes=f=>{for(let a=read(N,'parentElement',f);a;a=read(N,'parentElement',a))" +
        "if(a instanceof HTMLDialogElement)return read(HTMLDialogElement.prototype,'open',a);return false}," +
        "valid=f=>{const c=read(F,'elements',f);for(let i=0;i<c.length;i++){const x=c[i]," +
        "P=x instanceof HTMLInputElement?I:x instanceof HTMLSelectElement?HTMLSelectElement.prototype:" +
        "x instanceof HTMLTextAreaElement?HTMLTextAreaElement.prototype:x instanceof HTMLButtonElement?HTMLButtonElement.prototype:null;" +
        "if(P&&read(P,'willValidate',x)&&!read(ValidityState.prototype,'valid',read(P,'validity',x)))return false}return true}," +
        "send=(f,e,get)=>{if(!read(F,'noValidate',f)&&!valid(f)){wipe(e);return false}" +
        "const open=closes(f);let b=null,ev=null,held=false;" +
        "if(get){b=D.createElement.call(document,'button');" +
        "E.setAttribute.call(b,'type','submit');E.setAttribute.call(b,'formmethod','post');E.setAttribute.call(b,'hidden','');" +
        "N.appendChild.call(f,b)}" +
        "const c=x=>{if(read(V,'target',x)===f)ev=x}," +
        "h=x=>{if(read(V,'target',x)===f&&!read(V,'defaultPrevented',x)&&get){V.preventDefault.call(x);held=true}};" +
        "T.addEventListener.call(window,'submit',c,true);T.addEventListener.call(window,'submit',h);" +
        "try{F.requestSubmit.call(f,b)}catch(x){ev=null}finally{T.removeEventListener.call(window,'submit',c,true);" +
        "T.removeEventListener.call(window,'submit',h);if(b)E.remove.call(b)}" +
        "const took=!!ev&&read(V,'defaultPrevented',ev),dialog=read(F,'method',f)==='dialog'," +
        "went=!!ev&&!held&&(took||!dialog||open),page=went&&(took||dialog);" +
        "if(page)T.addEventListener.call(window,'pagehide',()=>wipe(e),{once:true});else wipe(e);return went}," +
        "set=(e,v)=>{Object.getOwnPropertyDescriptor(I,'value').set.call(e,v);" +
        "const q=x=>{V.preventDefault.call(x);V.stopImmediatePropagation.call(x)};T.addEventListener.call(window,'submit',q,true);" +
        "try{T.dispatchEvent.call(e,new Event('input',{bubbles:true}));T.dispatchEvent.call(e,new Event('change',{bubbles:true}))}" +
        "finally{T.removeEventListener.call(window,'submit',q,true)}}," +
        "fits=e=>e instanceof HTMLInputElement&&['text','tel','password','number'].includes(read(I,'type',e))," +
        "secret=(e,v)=>{if(!fits(e))return false;['pattern','min','max','step','dir'].forEach(n=>E.removeAttribute.call(e,n));" +
        "E.setAttribute.call(e,'readonly','');" +
        "const s=read(HTMLElement.prototype,'style',e),C=CSSStyleDeclaration.prototype,u=Object.getOwnPropertyDescriptor(I,'value').set," +
        "w=[['field-sizing','fixed'],['-webkit-text-security','disc'],['transition','none'],['animation','none']];" +
        "w.forEach(([n,x])=>C.setProperty.call(s,n,x,'important'));u.call(e,'1');const k=getComputedStyle(e)," +
        "beaten=[['field-sizing','fixed'],['-webkit-text-security','disc'],['transition-property','none'],['animation-name','none']]" +
        ".some(([n,x])=>{const y=C.getPropertyValue.call(k,n);return y!==''&&y!==x});u.call(e,'');" +
        "if(beaten){E.removeAttribute.call(e,'readonly');return false}set(e,v);return true}," +
        "wipe=e=>{if(fits(e)){set(e,'');E.removeAttribute.call(e,'readonly')}};"

    /// **A sign-in page as a person sees it** (the spec, section B): the Mac's own helpers after `dom`, which the
    /// Linux broker keeps byte for byte without these. Each read goes through a prototype, as in `dom`. Google's sign-in
    /// page keeps a password field that nobody sees (`hiddenPassword`) beside its user name, and the first password field
    /// of the document got the password there.
    ///
    /// `seen` is a field or a control that a person can see and use: Chrome's `checkVisibility` with the opacity and the
    /// CSS visibility, a box of 2 px or more each way, not disabled (also by its fieldset), and no `aria-hidden="true"`
    /// or `inert` on it or on an ancestor. `first` is the first seen HTML field that a selector finds, `mine` the first
    /// seen field of a form's own (`own`, seen), `named` whether a field's `autocomplete` says `username`, and `who` the
    /// user field of the document: the one seen field whose `autocomplete` says `username` or `email`, else the one
    /// seen field. `press` clicks the one seen control with no form owner whose `id`, or the `id` of one of its three
    /// nearest ancestors, says next, continue, submit, sign in or log in (a control of a form would send that form); with
    /// none or several, it gives the field the key Enter. `onward` sends the user name: by its form, or with `press`.
    /// `beside` is a password field, seen or not, with the same form owner as a user field (none and none on Google's
    /// page): a hidden login dialog elsewhere does not make a search field a user name page. `leave` wipes a secret's
    /// field when the page goes, where a page with no form keeps it in the tab's history and Back shows it again; `clear`
    /// wipes a password or a code that a field still holds (`holds`), or a field that is readonly, and leaves an empty
    /// one alone: a wipe's events tell the page that a person emptied the field. `tag` marks a field of a page with no
    /// form once its secret is in (`data-vault-typed`: `password` or `otp`), and a look counts and empties it by that
    /// mark, whatever its type now: the one control that `press` clicks can be a "show password" control, which makes
    /// the field a text field. `scrub` empties such a field, of any type, with the same events, and `kind` reads its mark.
    static let steps = "const H=HTMLElement.prototype,R=DOMRectReadOnly.prototype,B=HTMLButtonElement.prototype;" +
        "const seen=e=>e instanceof HTMLElement&&E.checkVisibility.call(e,{checkOpacity:true,checkVisibilityCSS:true})&&" +
        "(r=>read(R,'width',r)>=2&&read(R,'height',r)>=2)(E.getBoundingClientRect.call(e))&&" +
        "!E.matches.call(e,':disabled')&&!E.closest.call(e,'[aria-hidden=true i],[inert]')," +
        "first=s=>{const c=$$(s);for(let i=0;i<c.length;i++)if(c[i] instanceof HTMLInputElement&&seen(c[i]))return c[i];" +
        "return null}," +
        "mine=(f,s)=>{const c=read(F,'elements',f);" +
        "for(let i=0;i<c.length;i++)if(E.matches.call(c[i],s)&&seen(c[i]))return c[i];return null}," +
        "says=(e,w)=>w.test(E.getAttribute.call(e,'autocomplete')||'')," +
        "named=e=>says(e,/(^|\\s)username(\\s|$)/i)," +
        "who=()=>{const c=$$('input[type=email],input[type=text],input[type=tel],input:not([type])');" +
        "let a=null,n=0,b=null,m=0;for(let i=0;i<c.length;i++){const x=c[i];" +
        "if(!(x instanceof HTMLInputElement)||!seen(x))continue;b=x;m++;" +
        "if(says(x,/(^|\\s)(username|email)(\\s|$)/i)){a=x;n++}}return n===1?a:m===1?b:null}," +
        "press=e=>{const c=$$('button,input[type=submit],input[type=button]');let one=null,n=0;" +
        "for(let i=0;i<c.length;i++){const b=c[i],P=b instanceof HTMLButtonElement?B:b instanceof HTMLInputElement?I:null;" +
        "if(!P||read(P,'form',b)||!seen(b))continue;for(let a=b,k=0;a&&k<4;a=read(N,'parentElement',a),k++)" +
        "if(/next|continue|submit|sign.?in|log.?in/i.test(read(E,'id',a))){one=b;n++;break}}" +
        "if(n===1){H.click.call(one);return}" +
        "['keydown','keypress','keyup'].forEach(t=>T.dispatchEvent.call(e,new KeyboardEvent(t,{key:'Enter',code:'Enter'," +
        "keyCode:13,which:13,bubbles:true,cancelable:true})))}," +
        "onward=(e,f)=>{if(!f)return press(e);try{F.requestSubmit.call(f)}catch(x){}}," +
        "beside=u=>{const c=$$('input[type=password]'),f=form(u);" +
        "for(let i=0;i<c.length;i++)if(c[i] instanceof HTMLInputElement&&form(c[i])===f)return true;return false}," +
        "leave=e=>T.addEventListener.call(window,'pagehide',()=>wipe(e),{once:true})," +
        "holds=e=>e instanceof HTMLInputElement&&!!(read(I,'value',e)||E.hasAttribute.call(e,'readonly'))," +
        "clear=e=>{if(holds(e))wipe(e)}," +
        "tag=(e,w)=>E.setAttribute.call(e,'data-vault-typed',w),kind=e=>E.getAttribute.call(e,'data-vault-typed')," +
        "scrub=e=>{if(!holds(e))return;try{set(e,'')}catch(x){}E.removeAttribute.call(e,'readonly')};"

    static func fillScript(_ login: VaultLogin) throws -> String {
        // Recheck location inside the same script that fills: no check/use gap between tab navigation and fill. The
        // user name goes into the first user field of the form itself (`own`), and the password with `secret`. The
        // origin and the action are read again just before the submit, because the page's own listeners of the input
        // events run in between; a form that moved sends nothing and gets its password field emptied. `send` wipes the
        // password field after the submit too (`not-sent`: no submit event came, the submit threw, or the vault held it).
        let origin = try jsonString(login.origin)
        return """
        (()=>{\(dom)if(location.origin!==\(origin))return 'wrong-origin';
        const p=$(document,'input[type=password]');const f=p&&form(p);if(!f)return 'no-form';
        if(away(f))return 'wrong-action';const g=post(f),u=own(f,'input[type=email],input[type=text],input:not([type])');
        if(u)set(u,\(try jsonString(login.username)));if(!secret(p,\(try jsonString(login.password))))return 'bad-field';
        if(away(f)||location.origin!==\(origin)){wipe(p);return 'moved';}return send(f,p,g)?'filled':'not-sent';})()
        """
    }

    static let otpSelector = "input[autocomplete=one-time-code],input[name*=otp i],input[id*=otp i],input[name=code],input[id=code]"
    static func checkScript(_ origin: String) throws -> String {
        // A page that is still loading can get its form later. Without a field it is `loading`, never `none`:
        // `signIn` takes only `none` for signed in and only `otp` for a code page. Every other answer is a refusal.
        // A password or a code that is still in the page after its submit (a page that did not go: an answer of 204, a
        // form into a hidden frame) is wiped, so that no later click sends it: a button of the markup can send its form
        // by GET, or to another site.
        """
        (()=>{\(dom)if(location.origin!==\(try jsonString(origin)))return 'wrong-origin';
        const p=$(document,'input[type=password]'),k=$(document,\(try jsonString(otpSelector)));wipe(p);wipe(k);
        return p?'form':k?'otp':read(D,'readyState',document)==='loading'?'loading':'none';})()
        """
    }

    static func otpScript(_ origin: String, code: String) throws -> String {
        // The same checks as the fill, also again just before the submit.
        let origin = try jsonString(origin)
        return """
        (()=>{\(dom)if(location.origin!==\(origin))return 'wrong-origin';
        const e=$(document,\(try jsonString(otpSelector)));const f=e&&form(e);if(!f)return 'no-form';
        if(away(f))return 'wrong-action';const g=post(f);if(!secret(e,\(try jsonString(code))))return 'bad-field';
        if(away(f)||location.origin!==\(origin)){wipe(e);return 'moved';}return send(f,e,g)?'filled':'not-sent';})()
        """
    }

    /// **The step that the page shows** (the spec, section B), on the Mac. The password goes only into the first seen
    /// password field of the top document, on the login's origin. A field with a form owner keeps the fill's way:
    /// `filled` or `not-sent`, with the user name in the first seen user field of that form, and a form that markup
    /// puts ahead of the field (another site's action) refuses. A field with no form owner gets the user name in
    /// `who`'s field and the password, its mark (`tag`), then a wipe when the page goes and `press`: `pressed`. With no
    /// seen password field, a user field that says `username`, or one with a password field of the same form owner that
    /// nobody sees (`beside`: Google's), gets the user name and goes on (`user`): the vault looks for the password page
    /// next. Else `no-form`, and nothing typed.
    static func stepScript(_ login: VaultLogin) throws -> String {
        let origin = try jsonString(login.origin), user = try jsonString(login.username), word = try jsonString(login.password)
        return """
        (()=>{\(dom)\(steps)if(location.origin!==\(origin))return 'wrong-origin';
        const p=first('input[type=password]'),f=p&&form(p);
        if(f){if(away(f))return 'wrong-action';const g=post(f),u=mine(f,'input[type=email],input[type=text],input:not([type])');
        if(u)set(u,\(user));if(!secret(p,\(word)))return 'bad-field';
        if(away(f)||location.origin!==\(origin)){wipe(p);return 'moved';}return send(f,p,g)?'filled':'not-sent';}
        if(p){const u=who();if(u)set(u,\(user));if(!secret(p,\(word)))return 'bad-field';tag(p,'password');
        if(location.origin!==\(origin)){wipe(p);return 'moved';}leave(p);press(p);return 'pressed';}
        const u=who();if(!u||!named(u)&&!beside(u))return 'no-form';
        const o=form(u);if(o&&away(o))return 'wrong-action';set(u,\(user));
        if(location.origin!==\(origin)||o&&away(o))return 'moved';onward(u,o);return 'user';})()
        """
    }

    /// **A look at the tab**, after a step (the spec, sections B and C): `left` off the login's origin, `password` or
    /// `otp` for a field of that kind that a person sees, `loading` while the page is still read, else `none`. It
    /// wipes each password and code field that still holds a value or is readonly, seen or not, and no empty one; a
    /// field that the vault marked (`tag`) counts and is wiped by its mark, whatever its type now.
    static func lookScript(_ origin: String) throws -> String {
        """
        (()=>{\(dom)\(steps)if(location.origin!==\(try jsonString(origin)))return 'left';
        const p=$$('input[type=password]'),k=$$(\(try jsonString(otpSelector)));let a=false,b=false;
        for(let i=0;i<p.length;i++){clear(p[i]);if(seen(p[i]))a=true}for(let i=0;i<k.length;i++){clear(k[i]);if(seen(k[i]))b=true}
        const m=$$('input[data-vault-typed]');for(let i=0;i<m.length;i++){scrub(m[i]);if(seen(m[i])){if(kind(m[i])==='otp')b=true;else a=true}}
        return a?'password':b?'otp':read(D,'readyState',document)==='loading'?'loading':'none';})()
        """
    }

    /// **The authenticator's code** into the first seen code field: `otpScript`'s way for a field with a form owner,
    /// and the step's way (`tag`, `leave`, `press`: `pressed`) for one with none.
    static func codeScript(_ origin: String, code: String) throws -> String {
        let origin = try jsonString(origin), code = try jsonString(code)
        return """
        (()=>{\(dom)\(steps)if(location.origin!==\(origin))return 'wrong-origin';
        const e=first(\(try jsonString(otpSelector))),f=e&&form(e);if(!e)return 'no-form';
        if(f){if(away(f))return 'wrong-action';const g=post(f);if(!secret(e,\(code)))return 'bad-field';
        if(away(f)||location.origin!==\(origin)){wipe(e);return 'moved';}return send(f,e,g)?'filled':'not-sent';}
        if(!secret(e,\(code)))return 'bad-field';tag(e,'otp');if(location.origin!==\(origin)){wipe(e);return 'moved';}
        leave(e);press(e);return 'pressed';})()
        """
    }

    /// Reads the one field that a selector names (`capture`). The script checks the origin and reads in the same
    /// step, in the top document only, and answers in JSON, so every character of the value arrives without change.
    /// The answer stays inside the vault. A list of elements has no member that markup can shadow.
    static func captureScript(origin: String, selector: String) throws -> String {
        """
        (()=>{\(dom)if(location.origin!==\(try jsonString(origin)))return JSON.stringify({s:'wrong-origin'});
        let m;try{m=$$(\(try jsonString(selector)));}catch(x){return JSON.stringify({s:'bad-selector'});}
        if(m.length!==1)return JSON.stringify({s:'count',n:m.length});const e=m[0];
        const v=e instanceof HTMLInputElement?read(I,'value',e):e instanceof HTMLTextAreaElement?
        read(HTMLTextAreaElement.prototype,'value',e):e instanceof HTMLSelectElement?
        read(HTMLSelectElement.prototype,'value',e):read(Node.prototype,'textContent',e);
        return JSON.stringify({s:'ok',v:String(v==null?'':v)});})()
        """
    }

    /// The value of a capture script's answer, exactly as the page has it. An empty text: the tab does not show the
    /// page any more. Short values and values with white space are values.
    static func captured(_ answer: String) throws -> String {
        guard !answer.isEmpty else { throw VaultFailure.captureTab }
        guard answer.utf8.count <= 262_144, let object = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any],
              let state = object["s"] as? String else { throw VaultFailure.browser }
        switch state {
        case "ok":
            guard let value = object["v"] as? String else { throw VaultFailure.browser }
            guard !value.isEmpty else { throw VaultFailure.captureEmpty }
            return value
        case "wrong-origin": throw VaultFailure.captureTab
        case "count", "bad-selector": throw VaultFailure.captureField
        default: throw VaultFailure.browser
        }
    }

    /// Chrome's tabs: for each one its id and its address. It runs nothing in a page. The id stays a number: as text,
    /// AppleScript writes a number of 2^29 or more in an exponent form, and a tab id is frequently that large.
    static let tabsSource = """
        tell application id "com.google.Chrome"
            set found to {}
            repeat with w in windows
                repeat with t in tabs of w
                    set end of found to {(id of t) as integer, (URL of t) as text}
                end repeat
            end repeat
            return found
        end tell
        """

    /// The tabs of an answer to `tabsSource`. An item that is no pair of an id and an address is passed over.
    static func tabs(in answer: NSAppleEventDescriptor) -> [(id: Int, address: String)] {
        guard answer.numberOfItems > 0 else { return [] }
        return (1...answer.numberOfItems).compactMap { index in
            guard let pair = answer.atIndex(index), pair.numberOfItems == 2, let id = pair.atIndex(1)?.int32Value, id > 0,
                  let address = pair.atIndex(2)?.stringValue else { return nil }
            return (Int(id), address)
        }
    }

    /// The id of the one tab whose address is exactly the page's, in any window and in front or not. No such tab and
    /// more than one are refusals: the vault does not choose.
    static func chosenTab(for page: String, in tabs: [(id: Int, address: String)]) throws -> Int {
        let found = tabs.filter { $0.address == page }
        guard let one = found.first else { throw VaultFailure.captureTab }
        guard found.count == 1 else { throw VaultFailure.captureTabs }
        return one.id
    }

    /// Runs the capture script in the tab with this id, only while that tab still has this exact address.
    static func captureSource(tab id: Int, address: String, origin: String, selector: String) throws -> String {
        return """
        tell application id "com.google.Chrome"
            repeat with w in windows
                repeat with t in tabs of w
                    if (id of t as integer) is \(id) then
                        considering case
                            if (URL of t) is \(quoted(address)) then return (execute t javascript \(quoted(try captureScript(origin: origin, selector: selector))))
                        end considering
                        return ""
                    end if
                end repeat
            end repeat
            return ""
        end tell
        """
    }

    /// Reads the field in the one Chrome tab that shows `page`, the address that the hub confirmed. The tab need not be
    /// in front: an agent that works through a browser extension cannot bring it there.
    static func capture(page: String, selector: String) async throws -> String {
        try chromeReady()
        return try await onMainThread { try captureOnMainThread(page: page, selector: selector) }
    }

    @MainActor private static func captureOnMainThread(page: String, selector: String) throws -> String {
        guard let url = URL(string: page), URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.isEmpty == false else {
            throw VaultFailure.hub
        }
        let id = try chosenTab(for: page, in: tabs(in: run(tabsSource)))
        return try captured(run(captureSource(tab: id, address: page, origin: VaultLogin.origin(of: url), selector: selector)).stringValue ?? "")
    }

    /// **What stops a sign-in in Chrome now, in one word** (the spec, section D): `ok`, `launching`, `not_running`,
    /// `no_window`, `not_asked`, `refused`, `javascript_off` or `error`. Chrome runs one harmless script for this app; no
    /// page is read, and the page in front does not matter. A Chrome that does not run is not started. `quiet` (the
    /// Mac's reading, with nobody there) shows no question of macOS; without it (the installer, with a person there)
    /// macOS asks now and waits for the answer, on a thread of its own.
    static func chromeCause(quiet: Bool) async -> (cause: String, number: Int?) {
        guard launched else { return ("launching", nil) }
        // The HTTP discovery request is passive. Approval-only Chrome returns 404.
        return await chooseBrowser(candidateBrowsers(), devTools: { id -> (cause: String, number: Int?)? in
            guard let endpoint = await SignInBrowser.discover(id, checkPages: true) else { return nil }
            return (endpoint.hasPage ? "ok" : "no_window", nil)
        }, chrome: { await appleEventsCause(quiet: quiet) })
    }

    /// `chromeCause` for Chrome's Apple Events, the route of a sign-in where no browser offers a DevTools endpoint.
    private static func appleEventsCause(quiet: Bool) async -> (cause: String, number: Int?) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty {
            // The installer's check, with a person there, starts Chrome, as its script did: a person who quit Chrome
            // after the tick would read the words of Automation, the wrong cause. The Mac's reading starts nothing.
            guard !quiet, await startChrome() else { return ("not_running", nil) }
        }
        let allowed = quiet ? permission(ask: false) : await askedPermission()
        switch allowed {
        case 0: break
        case -1744: return ("not_asked", nil)
        case -1743: return ("refused", nil)
        case -600: return ("not_running", nil)
        default: return ("error", Int(allowed))
        }
        // The installer's check, with a person there, waits up to 10 seconds while Chrome has no window yet (a slow
        // start, the profile picker): it would read the words of Automation, the wrong cause.
        var read = await chromeProbe()
        for _ in 0..<10 where !quiet && read.cause == "no_window" {
            try? await Task.sleep(for: .seconds(1))
            read = await chromeProbe()
        }
        return read
    }

    /// **The browser of a sign-in, and of `chromeCause`** (R05's readers, 1 December 2026): the first of `ids` (the
    /// default browser first) whose default profile offers an unattended DevTools endpoint, else Chrome by Apple
    /// Events. macOS asks only about Chrome, and a question about Brave, Arc or Edge would be new on the owner's
    /// screen: those take part only by such an endpoint, so where the default one has none, the check and a sign-in
    /// read Chrome, and say what Chrome needs, as before.
    static func chooseBrowser<T>(_ ids: [String], devTools: (String) async -> T?, chrome: () async throws -> T) async rethrows -> T {
        for id in ids {
            if let found = await devTools(id) { return found }
        }
        return try await chrome()
    }

    /// **One harmless script in the active tab of each Chrome window, and what the answers say** (Area Setup's reviews,
    /// 20 November 2026): the menu item Allow JavaScript from Apple Events belongs to a profile, and a sign-in runs in a
    /// tab of any window of any profile. On the Mac Studio "Default" had the tick and the agent's "Profile 1" had none,
    /// so a check of the front window alone said ok while each sign-in failed. One window whose profile has no tick
    /// answers 12 at once: `javascript_off`, also for a profile that the agents never use (tick it there too, or close
    /// its window). A window that has no tab to run in (a picture in picture) counts for nothing while another passes.
    /// A tab that gives no answer in 10 seconds (crashed or discarded) ends the round at once with -1712: each such window
    /// would hold the vault's main thread for 10 seconds more.
    static let probeSource = """
        tell application id "com.google.Chrome"
            set passed to 0
            set other to 0
            repeat with w in windows
                try
                    execute active tab of w javascript "1"
                    set passed to passed + 1
                on error number n
                    if n is 12 then return 12
                    if n is -1712 then return -1712
                    set other to n
                end try
            end repeat
            if passed > 0 then return 0
            if other is not 0 then return other
            return -1728
        end tell
        """

    /// The word of `probeSource`'s number: 0 when each window passed, 12 for a profile with no tick, -1728 or -1719 for
    /// no window that could run it, any other number an error of Chrome or of macOS.
    static func probeCause(_ number: Int) -> (cause: String, number: Int?) {
        switch number {
        case 0: return ("ok", nil)
        case 12: return ("javascript_off", nil)
        case -1728, -1719: return ("no_window", nil)
        default: return ("error", number)
        }
    }

    private static func chromeProbe() async -> (cause: String, number: Int?) {
        do {
            let number = try await onMainThread { () -> Int in Int(try run(probeSource).int32Value) }
            return probeCause(number)
        } catch let chrome as VaultChromeError {
            return [-1728, -1719].contains(chrome.number) ? ("no_window", nil) : ("error", chrome.number)
        } catch {
            switch error as? VaultFailure {
            case .chromeJavaScriptOff?: return ("javascript_off", nil)
            case .chromeRefused?: return ("refused", nil)
            case .chromeNotAsked?: return ("not_asked", nil)
            case .chromeNotRunning?: return ("not_running", nil)
            case .vaultStarting?: return ("launching", nil)
            default: return ("error", nil)
            }
        }
    }

    /// Chrome started for the installer's check, and running within 10 seconds, with a moment for its first window.
    private static func startChrome() async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) else { return false }
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        for _ in 0..<20 where NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty else { return false }
        try? await Task.sleep(for: .seconds(2))
        return true
    }

    /// AppleScript inside the hardened process: no `osascript` child and no command line. Chrome gets 10 seconds at
    /// most for each script (`with timeout`, then -1712).
    @MainActor private static func run(_ source: String) throws -> NSAppleEventDescriptor {
        var error: NSDictionary?
        guard let apple = NSAppleScript(source: "with timeout of 10 seconds\n\(source)\nend timeout") else { throw VaultFailure.browser }
        let result = apple.executeAndReturnError(&error)
        // AppleScript errors can include the source. Never log or return the error dictionary: its number only.
        if let error { throw failure(error) }
        return result
    }

    /// **The cause of an AppleScript error, by its number only** (the spec, section A): never its message, which can
    /// hold the script and so the password. Chrome's 12 is its `kJavaScriptUnsupported` (Chromium's
    /// `chrome/browser/ui/cocoa/applescript/error_applescript.h`): the menu item Allow JavaScript from Apple Events has no
    /// tick. -600: no such program runs; -1743: macOS refused this app control of Chrome; -1744: macOS has not asked yet.
    static func failure(_ error: NSDictionary) -> Error {
        guard let number = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue else { return VaultFailure.chromeError }
        switch number {
        case -600: return VaultFailure.chromeNotRunning
        case -1743: return VaultFailure.chromeRefused
        case -1744: return VaultFailure.chromeNotAsked
        case 12: return VaultFailure.chromeJavaScriptOff
        default: return VaultChromeError(number: number)
        }
    }

    static let chromeID = "com.google.Chrome"
    private static let browsers: [(id: String, team: String, profile: String)] = [
        (chromeID, "EQHXZ8M8AV", "Google/Chrome"),
        ("com.brave.Browser", "KL8N8XSYF4", "BraveSoftware/Brave-Browser"),
        ("company.thebrowser.Browser", "S6N382Y83G", "Arc/User Data"),
        ("com.microsoft.edgemac", "UBF8T346G9", "Microsoft Edge")
    ]

    private static func candidateBrowsers() -> [String] {
        let handler = LSCopyDefaultHandlerForURLScheme("https" as CFString)?.takeRetainedValue() as String?
        let others = browsers.map { $0.id }
        let preferred = others.first { $0.caseInsensitiveCompare(handler ?? "") == .orderedSame }
        let ids = [preferred].compactMap { $0 } + others.filter { $0 != preferred }
        let running = ids.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        return running.isEmpty ? [chromeID] : running
    }

    /// **macOS's question about Chrome**: none on the screen (`idle`), or one that waits for a person (`asking`), with
    /// the callers that wait for its answer. One question at a time, for a job's `chromeReady` (which waits for no
    /// answer) and for the installer's check (which waits): the check no longer asks a second time beside a job's
    /// question.
    private enum Question: Sendable {
        case idle
        case asking([CheckedContinuation<OSStatus, Never>])
    }
    private static let question = OSAllocatedUnfairLock(initialState: Question.idle)

    /// Puts the question on the screen unless one is there, on a thread of its own; `waiter` gets the answer.
    private static func ask(_ waiter: CheckedContinuation<OSStatus, Never>?) {
        let asks = question.withLock { (state: inout Question) -> Bool in
            switch state {
            case .idle:
                state = .asking(waiter.map { [$0] } ?? [])
                return true
            case .asking(let waiters):
                state = .asking(waiters + (waiter.map { [$0] } ?? []))
                return false
            }
        }
        guard asks else { return }
        Thread.detachNewThread {
            let answer = permission(ask: true)
            let waiters = question.withLock { (state: inout Question) -> [CheckedContinuation<OSStatus, Never>] in
                defer { state = .idle }
                if case .asking(let waiters) = state { return waiters }
                return []
            }
            for waiter in waiters { waiter.resume(returning: answer) }
        }
    }

    /// macOS's answer, after its question when it has not asked yet: the one that waits on the screen, or a new one.
    private static func askedPermission() async -> OSStatus {
        await withCheckedContinuation { (asked: CheckedContinuation<OSStatus, Never>) in ask(asked) }
    }
    private static let log = Logger(subsystem: "com.founderizer.vault", category: "browser")

    /// **Chrome runs, and this app may control it**, read before any script and off the main thread (the spec,
    /// section A): a script's `tell application` starts a Chrome that does not run, and its first Apple Event makes
    /// macOS ask its question, while the script waits with nobody there to answer it. Where macOS has not asked yet, it
    /// asks now, once, on a thread of its own, and this job says so at once: a person at the Mac clicks Allow.
    static func chromeReady() throws {
        guard launched else { throw VaultFailure.vaultStarting }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty else {
            throw VaultFailure.chromeNotRunning
        }
        switch permission(ask: false) {
        case 0: return
        case -1744:
            // The question waits on the screen for a person, and one is enough: each job meanwhile asks no other one.
            ask(nil)
            throw VaultFailure.chromeNotAsked
        case -1743: throw VaultFailure.chromeRefused
        case -600: throw VaultFailure.chromeNotRunning
        case let status: throw VaultChromeError(number: Int(status))
        }
    }

    /// macOS's answer for this app's Apple Events to Chrome: 0, or a number of `failure`'s. `ask` false shows nothing.
    static func permission(ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: chromeID)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }

    /// **The Chrome that Apple Events reach is the owner's** (R05's readers, 1 December 2026): `tell application id`
    /// reaches any running copy of the bundle, also one that a program of the agents' user started with a profile of
    /// its own and a debugging port, which would read what a fill types. So a script with a login goes only while one
    /// copy runs and the default profile's singleton lock names it (`lockOwner`, SignInBrowser.profileOwner).
    static func ownersChrome(running: [pid_t], lockOwner: pid_t?) -> Bool {
        running.count == 1 && lockOwner == running[0]
    }

    static func ownersChrome() -> Bool {
        ownersChrome(running: NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).map(\.processIdentifier),
                     lockOwner: SignInBrowser.defaultProfile(chromeID).flatMap { SignInBrowser.profileOwner($0) })
    }

    protocol SignInTabs {
        func close()
        func tab(origin: String, script: String, id: Int) async throws -> (id: Int, answer: String)
        func look(origin: String, script: String, id: Int) async throws -> (answer: String, address: String)
    }

    /// The existing Apple Events permission is sufficient in a browser with no unattended debugger.
    /// Keep the native tab id for the whole flow. Arc uses text. Chrome uses a 32-bit integer.
    final class AppleEventTabs: SignInTabs {
        let bundle: String
        var selected: String?
        init(_ bundle: String) { self.bundle = bundle }

        func close() {}

        func hasTab(origin: String) async throws -> Bool {
            let source = """
                tell application id "\(bundle)"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (URL of t) starts with \(quoted(origin + "/")) then return true
                        end repeat
                    end repeat
                    return false
                end tell
                """
            return try await onMainThread { try run(source).booleanValue }
        }

        // Some Arc versions encode the script's string result as a JSON string.
        private var normalizeAnswer: String {
            bundle == "company.thebrowser.Browser" ?
                "if (length of said > 1) and (said starts with quote) and (said ends with quote) then set said to text 2 thru -2 of said" : ""
        }

        private var nativeID: String { bundle == "company.thebrowser.Browser" ? "((id of t) as text)" : "((id of t) as integer)" }

        func tab(origin: String, script: String, id: Int) async throws -> (id: Int, answer: String) {
            guard bundle == chromeID, ownersChrome() else {
                VaultBrowser.log.notice("sign-in: no fill, the running Chrome is not the one copy of its default profile")
                throw VaultFailure.chromeError
            }
            let comparison = id == 0 ? "true" : selected.map { "\(nativeID) is \($0)" } ?? "false"
            let source = """
                tell application id "\(bundle)"
                    set tried to 0
                    set lastSaid to "no-tab"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if \(comparison) then
                                if tried < 3 and (URL of t) starts with \(quoted(origin + "/")) then
                                    set tried to tried + 1
                                    set said to execute t javascript \(quoted(script))
                                    if said is missing value then set said to ""
                                    set said to said as text
                                    \(normalizeAnswer)
                                    if {"wrong-origin", "no-form", "wrong-action"} does not contain said then return {\(nativeID), said}
                                    set lastSaid to said
                                end if
                            end if
                        end repeat
                    end repeat
                    return {missing value, lastSaid}
                end tell
                """
            let textID = bundle == "company.thebrowser.Browser"
            let (key, answer) = try await onMainThread { try Self.tabAnswer(run(source), textID: textID) }
            if let key { selected = key }
            return (key == nil ? 0 : 1, answer)
        }

        /// The `{id, answer}` of `tab`: the tab's id as the script's next comparison writes it (Chrome's 32-bit
        /// integer, also one of 2^30 or more, or Arc's text), or none where no tab took the script.
        static func tabAnswer(_ result: NSAppleEventDescriptor, textID: Bool) throws -> (key: String?, answer: String) {
            guard result.numberOfItems == 2, let key = result.atIndex(1),
                  let answer = result.atIndex(2)?.stringValue else { throw VaultFailure.signinUnknown }
            if ["no-tab", "wrong-origin", "no-form", "wrong-action"].contains(answer) { return (nil, answer) }
            if textID {
                guard let text = key.stringValue, !text.isEmpty else { throw VaultFailure.signinUnknown }
                return (quoted(text), answer)
            }
            guard key.int32Value > 0 else { throw VaultFailure.signinUnknown }
            return (String(key.int32Value), answer)
        }

        /// The `{answer, address}` of `look`.
        static func lookAnswer(_ result: NSAppleEventDescriptor) throws -> (answer: String, address: String) {
            guard result.numberOfItems == 2, let answer = result.atIndex(1)?.stringValue,
                  let address = result.atIndex(2)?.stringValue else { throw VaultFailure.signinUnknown }
            return (answer, address)
        }

        func look(origin: String, script: String, id: Int) async throws -> (answer: String, address: String) {
            guard id == 1, let selected else { return ("closed", "") }
            let source = """
                tell application id "\(bundle)"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if \(nativeID) is \(selected) then
                                set here to URL of t as text
                                if not (here starts with \(quoted(origin + "/"))) then return {"left", here}
                                set said to execute t javascript \(quoted(script))
                                if said is missing value then set said to ""
                                set said to said as text
                                \(normalizeAnswer)
                                return {said, here}
                            end if
                        end repeat
                    end repeat
                    return {"closed", ""}
                end tell
                """
            return try await onMainThread { try Self.lookAnswer(run(source)) }
        }
    }

    private static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// One browser WebSocket for the whole sign-in. Chrome's own tab ids are strings. The flow uses small
    /// integer handles scoped to this job. Once it chooses a target, no change of tab order can change its handle.
    final class SignInBrowser: SignInTabs {
        let connection: NWConnection
        func close() { connection.cancel() }
        private var sequence = 0
        private var targets: [String] = []
        private var sessions: [String: String] = [:]
        struct World {
            let frame: String
            let loader: String
            let unique: String
        }
        private var worlds: [String: World] = [:]

        init(url: URL) {
            let websocket = NWProtocolWebSocket.Options()
            websocket.maximumMessageSize = 1 << 20
            websocket.autoReplyPing = true
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            parameters.preferNoProxies = true
            parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
            connection = NWConnection(to: .url(url), using: parameters)
        }

        static func endpoint(_ text: String) throws -> (URL, UInt16) {
            let lines = text.split(separator: "\n")
            guard lines.count == 2, let port = UInt16(lines[0]), port > 0,
                  lines[1].range(of: #"^/devtools/browser(?:/[A-Za-z0-9-]{1,64})?$"#, options: .regularExpression) != nil,
                  let url = URL(string: "ws://127.0.0.1:\(port)\(lines[1])") else { throw VaultFailure.chromeError }
            return (url, port)
        }

        static func profileEndpoint(_ profile: URL) throws -> (URL, UInt16) {
            let file = profile.appendingPathComponent("DevToolsActivePort")
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw VaultFailure.chromeError }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG else {
                throw VaultFailure.chromeError
            }
            var bytes = [UInt8](repeating: 0, count: 256)
            let count = read(fd, &bytes, bytes.count)
            guard count > 0, count < bytes.count, let text = String(bytes: bytes.prefix(count), encoding: .ascii) else {
                throw VaultFailure.chromeError
            }
            return try endpoint(text)
        }

        /// The process that holds a profile: the browser's singleton lock names it, as `<host name>-<pid>`.
        static func profileOwner(_ profile: URL, readLink: (String) throws -> String = {
            try FileManager.default.destinationOfSymbolicLink(atPath: $0)
        }) -> pid_t? {
            guard let target = try? readLink(profile.appendingPathComponent("SingletonLock").path),
                  let suffix = target.split(separator: "-").last, let pid = pid_t(suffix), pid > 0 else { return nil }
            return pid
        }

        /// The bundle's own default profile, where the owner's tabs and sign-ins are.
        static func defaultProfile(_ id: String) -> URL? {
            VaultBrowser.browsers.first { $0.id == id }.map {
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
                    .appendingPathComponent($0.profile)
            }
        }

        struct Endpoint {
            let url: URL
            let port: UInt16
            let pid: pid_t
            let bundle: String
            let hasPage: Bool
        }

        private final class LocalDiscovery: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
            func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
                completionHandler(nil)
            }
        }

        static func advertisedURL(_ data: Data, status: Int, port: UInt16) -> URL? {
            guard status == 200, let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let address = info["webSocketDebuggerUrl"] as? String, let ws = URL(string: address),
                  let (url, _) = try? endpoint("\(port)\n\(ws.path)"), address == url.absoluteString else { return nil }
            return url
        }

        /// **Only the bundle's default profile** (the owner's own): its singleton lock names the process, which must be
        /// a running app of that bundle, signed by its team, and listen on the port of the profile's
        /// `DevToolsActivePort`; the endpoint that it serves must be the one in that file. A browser that another
        /// program started with a profile of its own and a debugging port (an agent's shell can) holds no default
        /// profile, and gets no fill. A command-line endpoint serves /json/version. The consent-based endpoint in
        /// chrome://inspect refuses that request. Only the former gets a WebSocket handshake.
        static func discover(_ id: String, checkPages: Bool = false, origin: String? = nil) async -> Endpoint? {
            guard let profile = defaultProfile(id), let pid = profileOwner(profile),
                  NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == id,
                  let (url, port) = try? profileEndpoint(profile),
                  await socketBelongsToBrowser(pid, id, port: port) else { return nil }
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            config.urlCredentialStorage = nil
            config.httpCookieStorage = nil
            config.timeoutIntervalForResource = 2
            let client = URLSession(configuration: config, delegate: LocalDiscovery(), delegateQueue: nil)
            defer { client.invalidateAndCancel() }
            guard let address = URL(string: "http://127.0.0.1:\(port)/json/version"),
                  let (data, response) = try? await client.data(from: address),
                  let http = response as? HTTPURLResponse,
                  advertisedURL(data, status: http.statusCode, port: port) == url else { return nil }
            var hasPage = true
            if checkPages {
                let pages = address.deletingLastPathComponent().appendingPathComponent("list")
                guard let (data, reply) = try? await client.data(from: pages), (reply as? HTTPURLResponse)?.statusCode == 200,
                      let infos = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
                hasPage = infos.contains { info in
                    guard info["type"] as? String == "page" else { return false }
                    guard let origin else { return true }
                    return (info["url"] as? String)?.hasPrefix(origin + "/") == true
                }
            }
            return Endpoint(url: url, port: port, pid: pid, bundle: id, hasPage: hasPage)
        }

        static func openBrowser(_ endpoint: Endpoint) async throws -> SignInBrowser {
            let browser = SignInBrowser(url: endpoint.url)
            browser.connection.start(queue: DispatchQueue(label: "vault.signin.cdp"))
            do {
                _ = try await browser.call("Browser.getVersion", [:], nil)
                guard case .hostPort(_, let localPort)? = browser.connection.currentPath?.localEndpoint,
                      await socketBelongsToBrowser(endpoint.pid, endpoint.bundle, port: endpoint.port, client: localPort.rawValue)
                else { throw VaultFailure.chromeError }
                return browser
            } catch {
                browser.connection.cancel()
                throw error
            }
        }

        /// Match the listener before discovery, then the established socket before sending any script.
        /// lsof and its pipe run on a worker queue outside Swift's cooperative executor.
        private static func socketBelongsToBrowser(_ pid: pid_t, _ id: String, port: UInt16, client: UInt16? = nil) async -> Bool {
            await withCheckedContinuation { result in
                DispatchQueue.global(qos: .utility).async {
                    result.resume(returning: checkSocket(pid, id, port: port, client: client))
                }
            }
        }

        private static func checkSocket(_ pid: pid_t, _ id: String, port: UInt16, client: UInt16?) -> Bool {
            guard let team = VaultBrowser.browsers.first(where: { $0.id == id })?.team else { return false }
            let rule = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
            var requirement: SecRequirement?
            let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
            var code: SecCode?
            guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
                  SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
                  SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return false }

            let peer = "n127.0.0.1:\(port)" + (client.map { "->127.0.0.1:\($0)" } ?? "")
            let command = Process(), output = Pipe()
            command.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            command.arguments = ["-nP", "-a", "-p", String(pid), "-i4TCP@127.0.0.1:\(client ?? port)",
                                 client == nil ? "-sTCP:LISTEN" : "-sTCP:ESTABLISHED", "-Fn"]
            command.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
            command.standardOutput = output
            command.standardError = FileHandle.nullDevice
            do { try command.run() } catch { return false }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            return command.terminationStatus == 0 && String(decoding: data, as: UTF8.self).split(separator: "\n").contains(Substring(peer))
        }

        /// Read only the response with this command's id and session. Discard all CDP error text, which can include
        /// a script. A timeout cancels this connection. The job never resumes or retries on another socket.
        typealias Event = ([String: Any]) -> Void
        private func call(_ method: String, _ params: [String: Any], _ session: String?, seconds: Int = 8,
                          event: Event? = nil) async throws -> [String: Any] {
            sequence += 1
            let id = sequence
            var request: [String: Any] = ["id": id, "method": method, "params": params]
            request["sessionId"] = session
            let data = try JSONSerialization.data(withJSONObject: request)
            let deadline = DispatchWorkItem { [connection] in connection.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: deadline)
            defer { deadline.cancel() }
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "cdp", metadata: [meta])
            try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, Error>) in
                connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                    if error != nil { sent.resume(throwing: VaultFailure.chromeError) } else { sent.resume() }
                })
            }
            while true {
                let bytes: Data = try await withCheckedThrowingContinuation { received in
                    connection.receiveMessage { data, context, complete, error in
                        let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                        if error == nil, complete, meta?.opcode == .text, let data { received.resume(returning: data) }
                        else { received.resume(throwing: VaultFailure.chromeError) }
                    }
                }
                guard let response = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { throw VaultFailure.chromeError }
                guard response["sessionId"] as? String == session else { continue }
                if response["id"] == nil { event?(response); continue }
                guard response["id"] as? Int == id else { continue }
                guard response["error"] == nil, let result = response["result"] as? [String: Any] else { throw VaultFailure.chromeError }
                return result
            }
        }

        private func pages() async throws -> [(target: String, address: String)] {
            let result = try await call("Target.getTargets", [:], nil)
            guard let infos = result["targetInfos"] as? [[String: Any]] else { throw VaultFailure.chromeError }
            return infos.compactMap {
                guard $0["type"] as? String == "page", let target = $0["targetId"] as? String, let address = $0["url"] as? String
                else { return nil }
                return (target, address)
            }
        }

        /// Create a named isolated world in the top frame. Resolve its numeric id to Chrome's system-wide unique
        /// context id before the fill. A navigation to a new process can reuse a numeric id, but never that unique id.
        static func isolated(_ origin: String, _ script: String, saved: inout World?,
                             call: (String, [String: Any], Event?) async throws -> [String: Any]) async throws -> String {
            let tree = try await call("Page.getFrameTree", [:], nil)
            guard let top = tree["frameTree"] as? [String: Any], let frame = top["frame"] as? [String: Any],
                  let id = frame["id"] as? String, let address = frame["url"] as? String,
                  address.hasPrefix(origin + "/") else { return "wrong-origin" }
            let loader = frame["loaderId"] as? String ?? ""
            let unique: String
            if !loader.isEmpty, let saved, saved.frame == id, saved.loader == loader {
                unique = saved.unique
            } else {
                if saved != nil { _ = try await call("Runtime.disable", [:], nil) }
                let name = "vault-" + UUID().uuidString
                let world = try await call("Page.createIsolatedWorld", ["frameId": id, "worldName": name], nil)
                guard let context = world["executionContextId"] as? Int, context > 0 else { throw VaultFailure.chromeError }
                var matched: String?
                _ = try await call("Runtime.enable", [:]) { message in
                    guard message["method"] as? String == "Runtime.executionContextCreated",
                          let params = message["params"] as? [String: Any], let info = params["context"] as? [String: Any],
                          info["id"] as? Int == context, info["name"] as? String == name,
                          let aux = info["auxData"] as? [String: Any], aux["frameId"] as? String == id,
                          aux["type"] as? String == "isolated", aux["isDefault"] as? Bool == false else { return }
                    matched = info["uniqueId"] as? String
                }
                guard let matched, !matched.isEmpty else { throw VaultFailure.chromeError }
                saved = World(frame: id, loader: loader, unique: matched)
                unique = matched
            }
            let result: [String: Any]
            do {
                result = try await call("Runtime.evaluate", ["uniqueContextId": unique, "expression": script, "returnByValue": true], nil)
            } catch {
                throw VaultFailure.signinUnknown
            }
            guard result["exceptionDetails"] == nil, let remote = result["result"] as? [String: Any],
                  let answer = remote["value"] as? String else { throw VaultFailure.signinUnknown }
            return answer
        }

        private func evaluate(target: String, origin: String, script: String) async throws -> String {
            let session: String
            if let current = sessions[target] {
                session = current
            } else {
                let attached = try await call("Target.attachToTarget", ["targetId": target, "flatten": true], nil)
                guard let current = attached["sessionId"] as? String else { throw VaultFailure.chromeError }
                sessions[target] = current
                session = current
            }
            var saved = worlds[target]
            defer { worlds[target] = saved }
            return try await Self.isolated(origin, script, saved: &saved) { try await self.call($0, $1, session, event: $2) }
        }

        func tab(origin: String, script: String, id: Int) async throws -> (id: Int, answer: String) {
            let pages = try await pages().filter { $0.address.hasPrefix(origin + "/") }
            var last = "no-tab"
            for page in pages.filter({ id == 0 || (targets.indices.contains(id - 1) && targets[id - 1] == $0.target) }).prefix(3) {
                let answer = try await evaluate(target: page.target, origin: origin, script: script)
                if !["wrong-origin", "no-form", "wrong-action"].contains(answer) {
                    if !targets.contains(page.target) { targets.append(page.target) }
                    guard let handle = targets.firstIndex(of: page.target) else { throw VaultFailure.chromeError }
                    return (handle + 1, answer)
                }
                last = answer
            }
            return (0, last)
        }

        func look(origin: String, script: String, id: Int) async throws -> (answer: String, address: String) {
            guard targets.indices.contains(id - 1),
                  let page = try await pages().first(where: { $0.target == targets[id - 1] }) else { return ("closed", "") }
            guard page.address.hasPrefix(origin + "/") else { return ("left", page.address) }
            return (try await evaluate(target: page.target, origin: origin, script: script), page.address)
        }
    }

    /// **What a sign-in does next**, from the page's answers and the seconds since the job began (the spec, sections B
    /// and C), with no Chrome, so that its rules are tested as they run. The first step goes to any tab of the login's
    /// origin; each later step, look and code goes only to the tab that answered it. A step comes again only while
    /// nothing secret was typed: while the page shows no form (each second, 10 seconds at most), and once after the user
    /// name, when a look shows the password page (a look each second, 15 seconds at most, also while the tab is on
    /// another origin for a moment; a tab that closed, or the end, is `signinChallenge`). After the password or the code
    /// went, a look comes after 3 seconds and then each second, until three looks give the same answer at the same
    /// address, 15 seconds at most (else `signinUnknown`): `none` is signed in, `otp` the code (once, with a seed),
    /// `password` the site's refusal (unknown when nothing shows that the page took the submit: `pressed`, which a page
    /// can ignore, or `not-sent`; and always unknown after the code, as the code page came only after the site took the
    /// password), and a tab that left the site or closed is `left`, no failure: the login went, and the agent looks at
    /// the page. An end is final: a later answer gives the same move. An answer of no page's words keeps its tab, so that a last look wipes it. The whole job
    /// takes 50 seconds at most; the helper waits 90.
    struct SignInFlow {
        enum Move: Equatable {
            case step(tab: Int, after: Double), look(tab: Int, after: Double), code(tab: Int)
            case signedIn(code: Bool), left(code: Bool), failed(VaultFailure)
        }

        /// The looks after a submit: in which tab, since when, and the answers so far.
        struct Watch: Equatable {
            let tab: Int
            let since: Double
            var seen: [[String]] = []
        }

        /// **Where a sign-in is.** Each case holds only what its next answer needs: the tab exists from the first step
        /// that a tab answered, and `held` (nothing shows that the page took the submit) only for the password's
        /// submit, whose refusal it judges. The code's own submit says nothing of the password: the code page came
        /// only after the site took the password. `ended` is the end: it gives its move again, and changes no more.
        enum Phase: Equatable {
            /// The first step, in any tab of the origin: nothing typed.
            case first
            /// The user name went in `tab`: looks for the password page, until `since` + `looks`.
            case user(tab: Int, since: Double)
            /// The password page in `tab`: the step once more there.
            case second(tab: Int)
            /// The password went: looks for the end.
            case sent(Watch, held: Bool)
            /// The site asks for the code in `tab`.
            case code(tab: Int)
            /// The code went: looks for the end.
            case coded(Watch)
            /// The flow ended with `move`. `tab`: the tab that a last look wipes (0: none). `typed`: the password went,
            /// or can have gone.
            case ended(Move, tab: Int, typed: Bool)
        }
        static let noForm = 10.0, looks = 15.0, settle = 3.0, job = 50.0

        let seed: Bool
        private(set) var phase = Phase.first

        init(seed: Bool) { self.seed = seed }

        /// The tab that answered the first step that typed (or an answer of no page's words); 0 before.
        var tab: Int {
            switch phase {
            case .first: return 0
            case .user(let tab, _), .second(let tab), .code(let tab), .ended(_, let tab, _): return tab
            case .sent(let watch, _), .coded(let watch): return watch.tab
            }
        }

        /// The password went, or can have gone: an end after it never asks for the sign-in page again.
        var typed: Bool {
            switch phase {
            case .first, .user, .second: return false
            case .sent, .code, .coded: return true
            case .ended(_, _, let typed): return typed
            }
        }

        /// The move after an answer of the step, of a look (with its address) or of the code, at `now` seconds.
        mutating func next(_ answer: String, tab id: Int = 0, address: String = "", at now: Double) -> Move {
            switch phase {
            case .ended(let move, _, _):
                return move
            case .first, .second:
                let current = tab
                switch answer {
                case "filled", "pressed", "not-sent":
                    guard id > 0, phase == .first || id == current else {
                        return end(.failed(.signinUnknown), tab: current, typed: true)
                    }
                    return watch(.sent(Watch(tab: id, since: now), held: answer != "filled"), at: now)
                case "user" where phase == .first && id > 0:
                    phase = .user(tab: id, since: now)
                    return within(now + Self.looks, .look(tab: id, after: 1), at: now)
                        ?? end(.failed(.signinChallenge), tab: id, typed: false)
                case "user": return end(.failed(.signinChallenge), tab: current, typed: false)
                case "no-form" where phase == .first:
                    return within(Self.noForm, .step(tab: 0, after: 1), at: now) ?? end(.failed(.signinNoForm), tab: 0, typed: false)
                default:
                    // An answer of no page's words can come after the script typed: its tab gets the last look.
                    return end(.failed(VaultBrowser.fillFailure(answer)), tab: id > 0 ? id : current, typed: false)
                }
            case .user(let tab, let since):
                if answer == "password" {
                    phase = .second(tab: tab)
                    return within(Self.job, .step(tab: tab, after: 0), at: now) ?? end(.failed(.signinChallenge), tab: tab, typed: false)
                }
                // A tab on another origin is looked at again: a site can pass through one for a moment.
                if answer == "closed" { return end(.failed(.signinChallenge), tab: tab, typed: false) }
                return within(since + Self.looks, .look(tab: tab, after: 1), at: now) ?? end(.failed(.signinChallenge), tab: tab, typed: false)
            case .code(let tab):
                guard ["filled", "pressed", "not-sent"].contains(answer) else {
                    return end(.failed(VaultBrowser.codeFailure(answer)), tab: tab, typed: true)
                }
                return watch(.coded(Watch(tab: tab, since: now)), at: now)
            case .sent(var watch, let held):
                watch.seen.append([answer, address])
                phase = .sent(watch, held: held)
                guard let settled = settled(watch, at: now) else {
                    return within(watch.since + Self.looks, .look(tab: watch.tab, after: 1), at: now)
                        ?? end(.failed(.signinUnknown), tab: watch.tab, typed: true)
                }
                switch settled {
                case "none": return end(.signedIn(code: false), tab: watch.tab, typed: true)
                case "left", "closed": return end(.left(code: false), tab: watch.tab, typed: true)
                case "otp" where seed:
                    phase = .code(tab: watch.tab)
                    return within(Self.job, .code(tab: watch.tab), at: now) ?? end(.failed(.signinUnknown), tab: watch.tab, typed: true)
                case "otp": return end(.failed(.signinCode), tab: watch.tab, typed: true)
                case "password": return end(.failed(held ? .signinUnknown : .signinRefused), tab: watch.tab, typed: true)
                default: return end(.failed(.signinUnknown), tab: watch.tab, typed: true)
                }
            case .coded(var watch):
                watch.seen.append([answer, address])
                phase = .coded(watch)
                guard let settled = settled(watch, at: now) else {
                    return within(watch.since + Self.looks, .look(tab: watch.tab, after: 1), at: now)
                        ?? end(.failed(.signinUnknown), tab: watch.tab, typed: true)
                }
                switch settled {
                case "none": return end(.signedIn(code: true), tab: watch.tab, typed: true)
                case "left", "closed": return end(.left(code: true), tab: watch.tab, typed: true)
                case "otp": return end(.failed(.signinCode), tab: watch.tab, typed: true)
                // The site took the password (its code page came), so a password page after the code is no refusal of
                // the saved password.
                default: return end(.failed(.signinUnknown), tab: watch.tab, typed: true)
                }
            }
        }

        /// The answer of three looks in a row that gave the same answer at the same address, other than `loading`.
        private func settled(_ watch: Watch, at now: Double) -> String? {
            guard let last = watch.seen.last, last[0] != "loading", watch.seen.count >= 3, Set(watch.seen.suffix(3)).count == 1 else {
                return nil
            }
            return last[0]
        }

        /// The looks after a submit, from now.
        private mutating func watch(_ next: Phase, at now: Double) -> Move {
            phase = next
            let tab = self.tab
            return within(now + Self.looks, .look(tab: tab, after: Self.settle), at: now) ?? end(.failed(.signinUnknown), tab: tab, typed: true)
        }

        /// The end of the flow.
        private mutating func end(_ move: Move, tab: Int, typed: Bool) -> Move {
            phase = .ended(move, tab: tab, typed: typed)
            return move
        }

        /// The move, when its wait ends by `limit` and by the end of the whole job; else nil.
        private func within(_ limit: Double, _ move: Move, at now: Double) -> Move? {
            var after = 0.0
            if case .step(_, let wait) = move { after = wait }
            if case .look(_, let wait) = move { after = wait }
            return now + after <= min(limit, Self.job) ? move : nil
        }
    }

    /// If several browsers run, find the sign-in tab before trying a fill (`chooseBrowser`): Chrome's Apple Events
    /// where no DevTools endpoint has one, and Chrome's words where Chrome does not run. A search sends no script or
    /// secret to a page.
    private static func signInTabs(_ origin: String) async throws -> any SignInTabs {
        let ids = candidateBrowsers()
        return try await chooseBrowser(ids, devTools: { id -> (any SignInTabs)? in
            guard let endpoint = await SignInBrowser.discover(id, checkPages: ids.count > 1, origin: origin),
                  endpoint.hasPage else { return nil }
            return try? await SignInBrowser.openBrowser(endpoint)
        }, chrome: {
            try chromeReady()
            let tabs = AppleEventTabs(chromeID)
            if ids.count == 1 { return tabs }
            if try await tabs.hasTab(origin: origin) { return tabs }
            throw VaultFailure.signinNoTab
        })
    }

    /// **A sign-in, step by step in one tab** (the spec, sections B and C), as `SignInFlow` says: `code` when the
    /// authenticator's code went too, `left` when the tab left the login's site or closed after the login went (nobody
    /// saw the end, and the agent looks). Once the password went, an end is the site's refusal, a code that the vault
    /// cannot give, or `signinUnknown`, never words that ask for the sign-in page again, which would invite a second
    /// typing. After a failure, a last look wipes what the tab still holds.
    static func signIn(_ login: VaultLogin) async throws -> (code: Bool, left: Bool) {
        guard launched else { throw VaultFailure.vaultStarting }
        if let seed = login.totp { _ = try totp(seed: seed, at: Date().timeIntervalSince1970) }
        let step = try stepScript(login), check = try lookScript(login.origin)
        let browser = try await signInTabs(login.origin)
        defer { browser.close() }
        let clock = ContinuousClock(), start = clock.now
        func now() -> Double {
            let gone = start.duration(to: clock.now).components
            return Double(gone.seconds) + Double(gone.attoseconds) / 1e18
        }
        var flow = SignInFlow(seed: login.totp != nil)
        // The move that runs: it changes only after its answer, so an error belongs to it (`stepping`).
        var move = SignInFlow.Move.step(tab: 0, after: 0)
        do {
            while true {
                switch move {
                case .step(let id, let after):
                    try await Task.sleep(for: .seconds(after))
                    let said = try await browser.tab(origin: login.origin, script: step, id: id)
                    move = flow.next(said.answer, tab: said.id, at: now())
                case .look(let id, let after):
                    try await Task.sleep(for: .seconds(after))
                    let seen = try await browser.look(origin: login.origin, script: check, id: id)
                    move = flow.next(seen.answer, tab: id, address: seen.address, at: now())
                case .code(let id):
                    let code = try codeScript(login.origin, code: totp(seed: login.totp ?? "", at: Date().timeIntervalSince1970))
                    let said = try await browser.tab(origin: login.origin, script: code, id: id)
                    move = flow.next(said.answer, tab: said.id, at: now())
                case .signedIn(let code): return (code, false)
                case .left(let code): return (code, true)
                case .failed(let failure): throw failure
                }
            }
        } catch {
            let stepping = if case .step = move { true } else { false }
            if flow.tab > 0 { _ = try? await browser.look(origin: login.origin, script: check, id: flow.tab) }
            if let chrome = error as? VaultChromeError, flow.typed || stepping {
                log.notice("sign-in: Chrome error \(chrome.number, privacy: .public) \(flow.typed ? "after the fill" : "during a step", privacy: .public)")
            }
            throw endFailure(error, typed: flow.typed, stepping: stepping)
        }
    }

    /// The error that ends a sign-in: after the password went, `afterFillFailure`'s cause. A timeout (-1712) during a
    /// step is unknown too: Chrome can still run the script after it, and type. Every other error keeps its own cause:
    /// with 12, -1743 or -600 nothing ran.
    static func endFailure(_ error: Error, typed: Bool, stepping: Bool) -> Error {
        if typed { return afterFillFailure(error) }
        if stepping, (error as? VaultChromeError)?.number == -1712 { return VaultFailure.signinUnknown }
        return error
    }

    /// The cause of an end after the fill, when the login went: the site's refusal and a code that the vault cannot give
    /// stay; everything else (a Chrome error in a look, a stop) is unknown, never words that invite a second typing.
    static func afterFillFailure(_ error: Error) -> VaultFailure {
        switch error as? VaultFailure {
        case .signinCode?: return .signinCode
        case .signinRefused?: return .signinRefused
        default: return .signinUnknown
        }
    }

    /// The cause of a step's answer that ends the sign-in before the password went. An answer that is no page's own
    /// (none at all, another word) can come after the script typed: it is unknown, never Chrome's.
    static func fillFailure(_ answer: String) -> VaultFailure {
        switch answer {
        case "no-tab", "wrong-origin": return .signinNoTab
        case "no-form": return .signinNoForm
        case "wrong-action": return .signinWrongAction
        case "bad-field": return .signinBadField
        case "moved": return .signinMoved
        default: return .signinUnknown
        }
    }

    /// The cause of a code's answer that is not `filled`, after the login went: a code page with no field that the
    /// vault can fill wants a person's code; anything else is unknown.
    static func codeFailure(_ answer: String) -> VaultFailure {
        answer == "no-form" ? .signinCode : .signinUnknown
    }

    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        // Python's whitespace set also includes the four ASCII separators.
        scalar.properties.isWhitespace || (0x1c...0x1f).contains(scalar.value)
    }

    static func canonicalSeed(_ raw: String) -> String {
        let seed: String
        if raw.hasPrefix("otpauth://") {
            let parts = URLComponents(string: raw.replacingOccurrences(of: "+", with: " "))
            seed = parts?.queryItems?.first(where: { $0.name == "secret" })?.value ?? ""
        } else { seed = raw }
        return String(String.UnicodeScalarView(seed.uppercased().unicodeScalars.filter {
            !isWhitespace($0) && $0 != "-" && $0 != "="
        }))
    }

    static func totp(seed raw: String, at time: TimeInterval) throws -> String {
        var seed = raw, digits = 6, period = 30, algorithm = "SHA1"
        if raw.hasPrefix("otpauth://") {
            guard let parts = URLComponents(string: raw.replacingOccurrences(of: "+", with: " ")), parts.host == "totp" else { throw VaultFailure.login }
            let items = parts.queryItems ?? []
            guard Set(items.map(\.name)).count == items.count else { throw VaultFailure.login }
            let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            seed = values["secret"] ?? ""; algorithm = (values["algorithm"] ?? "SHA1").uppercased()
            guard let d = Int(values["digits"] ?? "6"), let p = Int(values["period"] ?? "30") else { throw VaultFailure.login }
            digits = d; period = p
        }
        guard (6...8).contains(digits), (1...300).contains(period), time >= 0, time.isFinite else { throw VaultFailure.login }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let clean = canonicalSeed(seed)
        var bits: UInt64 = 0, count = 0, key = Data()
        for character in clean {
            guard let value = alphabet.firstIndex(of: character) else { throw VaultFailure.login }
            bits = ((bits << 5) | UInt64(value)) & 0xffff; count += 5
            if count >= 8 { count -= 8; key.append(UInt8((bits >> count) & 255)) }
        }
        guard !key.isEmpty, bits & ((1 << count) - 1) == 0 else { throw VaultFailure.login }
        var counter = UInt64(time / Double(period)).bigEndian
        let data = withUnsafeBytes(of: &counter) { Data($0) }
        let symmetric = SymmetricKey(data: key)
        let mac: [UInt8]
        switch algorithm {
        case "SHA1": mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: symmetric))
        case "SHA256": mac = Array(HMAC<SHA256>.authenticationCode(for: data, using: symmetric))
        case "SHA512": mac = Array(HMAC<SHA512>.authenticationCode(for: data, using: symmetric))
        default: throw VaultFailure.login
        }
        let offset = Int(mac.last! & 15)
        let value = mac[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fffffff
        return String(format: "%0*u", digits, value % UInt32(pow(10.0, Double(digits))))
    }
}
