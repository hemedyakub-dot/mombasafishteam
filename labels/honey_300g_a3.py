"""MombasaFish 300 g honey labels, front and back, on one A3 sheet per honey (15 fronts + 15 backs = 15 jars).
Same design as the 500 g / 1 kg labels (Nov 2026). Text is outlined. Fonts: Cormorant Garamond (npm @expo-google-fonts), Lora. Units mm."""
import math, os, sys, cairosvg, fitz, qrcode
from fontTools.ttLib import TTFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
OUT=sys.argv[1]; FD=os.path.expanduser('~/.fonts/'); B=3.0; W,H=48.0,56.0; WT='300 g'
SB,MD,IT,BODY='CormorantGaramond_600SemiBold.ttf','CormorantGaramond_500Medium.ttf','CormorantGaramond_400Regular_Italic.ttf','Lora-Variable.ttf'
_f={}
def path(t,fn,size,x,y,trk=0,anchor='middle'):
    f=_f.setdefault(fn,TTFont(FD+fn)); gs=f.getGlyphSet(); cm=f.getBestCmap(); s=size/f['head'].unitsPerEm
    ns=[cm[ord(c)] for c in t]; ad=[f['hmtx'][n][0]*s for n in ns]; tot=sum(ad)+trk*size*(len(t)-1)
    if anchor=='middle': x-=tot/2
    pen=SVGPathPen(gs)
    for n,a in zip(ns,ad): gs[n].draw(TransformPen(pen,(s,0,0,-s,x,y))); x+=a+trk*size
    return pen.getCommands(),tot
P2=lambda d,c,w,x='':f'<path d="{d}" stroke="{c}" stroke-width="{w:.3f}" fill="none" stroke-linecap="round" stroke-linejoin="round" {x}/>'
def leaf(cx,cy,L,wd,ang,sw,G):
    a=math.radians(ang); ux,uy=math.cos(a),math.sin(a); px,py=-uy,ux
    P=lambda t,w:(cx+ux*L*t+px*wd*w, cy+uy*L*t+py*wd*w); f=lambda p:f'{p[0]:.3f},{p[1]:.3f}'
    o=[P2(f'M{cx:.3f},{cy:.3f} C{f(P(.25,.55))} {f(P(.75,.5))} {f(P(1,0))} C{f(P(.75,-.5))} {f(P(.25,-.55))} {cx:.3f},{cy:.3f}Z',G,sw),P2(f'M{cx:.3f},{cy:.3f} L{f(P(.93,0))}',G,sw*.7)]
    return o+[P2(f'M{f(P(t,0))} L{f(P(t+.12,s*.3))}',G,sw*.45) for t in(.22,.38,.54,.7) for s in(1,-1)]
def mangrove(cx,cy,k,G):
    sw=.3*k; o=[]
    for ang,L in((-90,15.5),(-58,13.5),(-122,13.5),(-28,10.5),(-152,10.5)):
        L*=k; a=math.radians(ang); c,s=math.cos(a),math.sin(a); o.append(P2(f'M{cx:.3f},{cy:.3f} L{cx+c*L:.3f},{cy+s*L:.3f}',G,sw*1.1))
        for d in(-42,42): o+=leaf(cx+c*L*.55,cy+s*L*.55,L*.36,L*.144,ang+d,sw,G)
        o+=leaf(cx+c*L,cy+s*L,L*.42,L*.17,ang,sw,G)
    for dx,ln in((-4.2,7),(.3,8.6),(4.4,6.8)):
        x0,y0,x1,y1=cx+dx*.35*k,cy+1.2*k,cx+dx*k,cy+ln*k
        o.append(P2(f'M{x0-.6*k:.3f},{y0-.5*k:.3f} L{x0+.6*k:.3f},{y0-.5*k:.3f} L{x0:.3f},{y0+.9*k:.3f}Z',G,sw*.8)); o.append(P2(f'M{x0:.3f},{y0+.9*k:.3f} Q{(x0+x1)/2+.3*k:.3f},{(y0+y1)/2:.3f} {x1:.3f},{y1:.3f}',G,sw*1.5))
    o.append(f'<circle cx="{cx}" cy="{cy}" r="{.7*k}" fill="{G}"/>')
    for fx,fy in((-6,-13),(6.2,-12.5),(-11.5,-2.5),(11.5,-3)):
        x,y=cx+fx*k,cy+fy*k
        for i in range(4):
            a=math.radians(45+90*i); px,py=x+math.cos(a)*.85*k,y+math.sin(a)*.85*k
            o.append(f'<ellipse cx="{px:.3f}" cy="{py:.3f}" rx="{.8*k:.3f}" ry="{.38*k:.3f}" transform="rotate({45+90*i} {px:.3f} {py:.3f})" fill="none" stroke="{G}" stroke-width="{sw*.75:.3f}"/>')
        o.append(f'<circle cx="{x:.3f}" cy="{y:.3f}" r="{.3*k:.3f}" fill="{G}"/>')
    return o
def acacia(cx,cy,k,G):
    sw=.28*k; o=[P2(f'M{cx:.3f},{cy+8*k:.3f} Q{cx-k:.3f},{cy+3*k:.3f} {cx:.3f},{cy:.3f}',G,sw*1.3)]
    for ang,L in((-90,17),(-60,14.5),(-120,14.5),(-32,11),(-148,11)):
        L*=k; a=math.radians(ang); ux,uy=math.cos(a),math.sin(a); px,py=-uy,ux; o.append(P2(f'M{cx:.3f},{cy:.3f} L{cx+ux*L:.3f},{cy+uy*L:.3f}',G,sw)); n=int(L/(1.45*k))
        for i in range(2,n+1):
            t=i/(n+.6); bx,by=cx+ux*L*t,cy+uy*L*t; ll=(1-.5*t)*2.3*k
            for s in(1,-1):
                dx,dy=(px*s*.9+ux*.45)*ll,(py*s*.9+uy*.45)*ll; mx,my=bx+dx/2,by+dy/2
                o.append(f'<ellipse cx="{mx:.3f}" cy="{my:.3f}" rx="{ll/2:.3f}" ry="{ll*.24:.3f}" transform="rotate({math.degrees(math.atan2(dy,dx)):.2f} {mx:.3f} {my:.3f})" fill="none" stroke="{G}" stroke-width="{sw*.6:.3f}"/>')
    for fx,fy,r in((-7,-11.5,3),(7.4,-12,3.2),(-13,-2.5,2.5),(13,-2,2.5)):
        x,y,r=cx+fx*k,cy+fy*k,r*k; o.append(P2(f'M{cx:.3f},{cy:.3f} L{x:.3f},{y:.3f}',G,sw*.6))
        for i in range(36):
            a=math.radians(i*10+(i%2)*6); rr=r*(.75+.25*(i%3)/2); c,s=math.cos(a),math.sin(a)
            o.append(P2(f'M{x+c*r*.25:.3f},{y+s*r*.25:.3f} L{x+c*rr:.3f},{y+s*rr:.3f}',G,sw*.45)); o.append(f'<circle cx="{x+c*rr:.3f}" cy="{y+s*rr:.3f}" r="{.13*k:.3f}" fill="{G}"/>')
    return o
def bee(x,y,s,G,BG):
    e=lambda cx,cy,rx,ry,f,x='':f'<ellipse cx="{cx}" cy="{cy}" rx="{rx}" ry="{ry}" fill="{f}" {x}/>'
    st=f'stroke="{G}" stroke-width=".16"'
    return [f'<g transform="translate({x:.3f},{y:.3f}) rotate(-25) scale({s:.3f})">',e(.2,-1.1,1.9,.85,BG,st+' transform="rotate(-25 .2 -1.1)"'),e(.9,-.9,1.5,.65,BG,st+' transform="rotate(-50 .9 -.9)"'),e(1.8,.3,1.6,.95,G)]+[P2(f'M{q},-.55 Q{q+.15},.3 {q},1.15',BG,.22) for q in(1.3,1.85,2.4)]+[e(-.1,.25,.75,.65,G),e(-1,.35,.45,.45,G),P2('M-1.3,0 Q-1.9,-.8 -2.2,-.9 M-1.2,0 Q-1.6,-.9 -1.7,-1.1',G,.12)]+[P2(f'M{q},.8 L{q-.3},1.6',G,.12) for q in(-.4,0,.4)]+['</g>']
def front(ox,oy,P):
    k=W/72; cx=ox+W/2; G,I,BG=P['acc'],P['light'],P['bg']
    o=[f'<rect x="{ox-B}" y="{oy-B}" width="{W+2*B}" height="{H+2*B}" fill="{BG}"/>']
    for i,s in((3.4*k,.35*k),(4.3*k,.15*k)): o.append(f'<rect x="{ox+i:.3f}" y="{oy+i:.3f}" width="{W-2*i:.3f}" height="{H-2*i:.3f}" rx="{1.2*k:.3f}" fill="none" stroke="{G}" stroke-width="{s:.3f}"/>')
    mx=W-19*k
    def T(t,fn,z,y,trk=0,c=G):
        d,tw=path(t,fn,z,cx,y,trk)
        if tw>mx: d,_=path(t,fn,z*mx/tw,cx,y,trk)
        o.append(f'<path d="{d}" fill="{c}"/>')
    y=oy+11*k; T('MombasaFish',SB,4.9*k,y,.02,I); r=y+2.6*k
    o.append(P2(f'M{cx-11*k:.3f},{r:.3f} H{cx-1.4*k:.3f} M{cx+1.4*k:.3f},{r:.3f} H{cx+11*k:.3f}',G,.2*k)); o.append(f'<path d="M{cx:.3f},{r-.9*k:.3f} L{cx+.9*k:.3f},{r:.3f} L{cx:.3f},{r+.9*k:.3f} L{cx-.9*k:.3f},{r:.3f}Z" fill="{G}"/>')
    T('NATURAL HONEY COLLECTION',MD,2.4*k,r+4.4*k,.2)
    ts=8.6*k
    for l,t in((P['l1'],.06),(P['l2'],.12)): ts=min(ts,ts*mx/path(l,MD,ts,cx,0,t)[1])
    T(P['l1'],MD,ts,r+13.6*k,.06); T(P['l2'],MD,ts,r+21.6*k,.12); T(P['sw'],IT,3.9*k,r+26.8*k,.01,I)
    o+=(mangrove if P['slug']=='mangrove' else acacia)(cx,oy+H-(23.5 if P['slug']=='mangrove' else 25)*k,.78*k,G)+bee(cx+17*k,oy+H-37*k,1.05*k,G,BG)
    T('NET WT '+WT,SB,3.4*k,oy+H-10*k,.12,I); T('PRODUCT OF KENYA',MD,2.0*k,oy+H-6.8*k,.22); return o
def back(ox,oy,P):
    cx=ox+W/2; ink,G=P['bg'],P['acc']; L0=ox+3.6; R0=ox+W-3.6; inner=R0-L0
    o=[f'<rect x="{ox-B}" y="{oy-B}" width="{W+2*B}" height="{H+2*B}" fill="{P["paper"]}"/>',f'<rect x="{ox-B}" y="{oy-B}" width="{W+2*B}" height="{7.6+B}" fill="{ink}"/>',P2(f'M{ox-B},{oy+7.6} H{ox+W+B}',G,.25)]
    def C(t,fn,z,y,trk=0,c=ink): o.append(f'<path d="{path(t,fn,z,cx,y,trk)[0]}" fill="{c}"/>')
    def L(t,fn,z,x,y,c=ink):
        d,tw=path(t,fn,z,x,y,0,'start'); o.append(f'<path d="{d}" fill="{c}"/>'); return tw
    def wrap(t,z,m):
        ls,c=[],''
        for w in t.split():
            n=(c+' '+w).strip()
            if path(n,BODY,z,0,0)[1]<=m or not c: c=n
            else: ls.append(c); c=w
        return ls+[c]
    C('MombasaFish',SB,3.5,oy+5.2,.02,P['light']); C(P['name'],SB,3.7,oy+11.5); C(P['sw'],IT,2.3,oy+14.6)
    z,lh=1.62,2.12; y=oy+17.7
    for t in wrap(P['desc'],z,inner): C(t,BODY,z,y); y+=lh
    y+=.35; C(f'Ingredients: Honey  ·  Net weight: {WT}',BODY,z,y); y+=1.0
    qs=11.5; qx=R0-qs; top=y; cw=qx-L0-1.8
    for t in('Batch No.','Packed','Best before'):
        y+=2.95; w=L(t,BODY,z,L0,y); o.append(P2(f'M{L0+w+.8:.3f},{y+.2:.3f} H{L0+cw:.3f}',ink,.12))
    y+=2.6
    q=qrcode.QRCode(border=0,error_correction=qrcode.constants.ERROR_CORRECT_M); q.add_data('https://mombasafish.com/honey'); q.make(); m=q.get_matrix(); c=qs/len(m)
    o.append('<path fill="%s" d="%s"/>'%(ink,''.join(f'M{qx+j*c:.3f},{top+1.1+i*c:.3f}h{c:.3f}v{c:.3f}h{-c:.3f}z' for i,row in enumerate(m) for j,v in enumerate(row) if v)))
    o.append(f'<path d="{path("Scan to order",BODY,1.35,qx+qs/2,top+qs+2.7)[0]}" fill="{ink}"/>')
    y=max(y,top+qs+3.2)+1.7
    for t in('Store in a cool, dry place away from direct sunlight.','Natural crystallisation may occur;','warm gently to liquefy.'): C(t,BODY,z,y); y+=lh
    y+=.35; C('Not suitable for infants under 12 months.',BODY,1.85,y); y+=1.1
    o.append(P2(f'M{L0:.3f},{y:.3f} H{R0:.3f}',G,.15)); y+=2.2
    for t in('Packed by: MombasaFish – The Big Fish Shop, Mombasa','mombasafish.com/honey  ·  WhatsApp 0787 668 888'):
        s=min(z,z*inner/path(t,BODY,z,0,0)[1]); C(t,BODY,s,y); y+=lh
    C('PRODUCT OF KENYA',SB,1.6,y+.1,.18); assert y+.1<oy+H-1.8,('back too tall',y-oy); return o
PR=[dict(slug='mangrove',name='Mangrove Honey',l1='MANGROVE',l2='HONEY',sw='Asali ya Mikoko',bg='#1F3B2D',acc='#C4A15A',light='#F2E6C9',paper='#F6EFDF',desc='Natural honey from bees foraging in the coastal mangrove ecosystems of the Kenyan coast.'),
    dict(slug='wild-forest',name='Wild Forest Honey',l1='WILD FOREST',l2='HONEY',sw='Asali ya Msituni',bg='#3B2A1E',acc='#B9A75E',light='#F0E4C8',paper='#F5EEDF',desc='Natural honey from bees foraging in forest and terrestrial flowering landscapes of Kenya.')]
svg=lambda w,h,b:(f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}mm" height="{h}mm" viewBox="0 0 {w} {h}">'+''.join(b)+'</svg>').encode()
SW,SH,GAP,NC,NR=297.0,420.0,3.0,5,6; cw,ch=W+2*B,H+2*B; x0=(SW-NC*cw-(NC-1)*GAP)/2; y0=(SH-NR*ch-(NR-1)*GAP)/2
doc=fitz.open()
for P in PR:
    b=['<rect width="100%" height="100%" fill="#fff"/>']
    for r in range(NR):
        for c in range(NC): b+=(front if r<NR//2 else back)(x0+c*(cw+GAP)+B,y0+r*(ch+GAP)+B,P)
    for x in[x0+c*(cw+GAP)+B+e for c in range(NC) for e in(0,W)]: b.append(P2(f'M{x},{y0-7} V{y0-1.5} M{x},{SH-y0+1.5} V{SH-y0+7}','#000',.2))
    for y in[y0+r*(ch+GAP)+B+e for r in range(NR) for e in(0,H)]: b.append(P2(f'M{x0-5.5},{y} H{x0-1.2} M{SW-x0+1.2},{y} H{SW-x0+5.5}','#000',.2))
    d,_=path(f'MombasaFish {P["name"]} 300 g - A3 - 15 fronts + 15 backs - trim {W:g} x {H:g} mm - print at 100% (actual size)',MD,2.6,x0,SH-4,0,'start'); b.append(f'<path d="{d}"/>')
    doc.insert_pdf(fitz.open('pdf',cairosvg.svg2pdf(bytestring=svg(SW,SH,b))))
    for n,f in(('front',front),('back',back)): cairosvg.svg2png(bytestring=svg(cw,ch,f(B,B,P)),write_to=f'/tmp/{P["slug"]}-{n}.png',output_width=1080)
doc.save(f'{OUT}/MombasaFish-Honey-300g-labels-A3.pdf'); print('ok',len(doc),x0,y0)
