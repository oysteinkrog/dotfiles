// Star Nest by Pablo Roman Andrioli (Kali), MIT License.
// https://www.shadertoy.com/view/XlfGRj
//
// Themed variant for the Shader Wallpaper plugin. Every setting is a top-level
// const so the plugin's Shader Tweaks panel shows it. The colour grade maps the
// original brightness onto three theme colours, then adds hues from a second
// palette (taken from Oystein's profile picture) by star depth, by slow colour
// clouds and along a warm highlight ramp. Each hue step keeps the brightness,
// so the star field looks the same and only the colour changes.
// Around the big bright core (found analytically from the tiling fold) it adds
// faint spiral dust lanes and a thin blue-white jet, like the picture; a
// filmic curve darkens the blacks and a fixed dither stops banding.
// A far blue-white jet on the sky (with a faint galaxy at its source) fades in
// and out over minutes. With variety above 0, the strength of the colour
// clouds, depth colours, warm ramp, halo and blue accents drifts slowly, so
// the look changes over the day while every change stays slow.
// While followTheme is true, shader-wallpaper-theme-sync rewrites the lines
// tagged @theme(...) from the Plasma colour scheme whenever it changes. The
// picture colours have no @theme tag and stay as they are.

// Shape
const int   iterations = 17;    // @range(4, 24, 1) @label("Fractal iterations")
const float formuparam = 0.53;  // @range(0.3, 0.8, 0.005) @label("Formula parameter")
const int   volsteps   = 20;    // @range(4, 30, 1) @label("Volume steps")
const float stepsize   = 0.1;   // @range(0.02, 0.3, 0.005) @label("Step size")
const float zoom       = 0.8;   // @range(0.1, 3.0, 0.01) @label("Zoom")
const float tile       = 0.85;  // @range(0.3, 1.5, 0.005) @label("Tile size")
const float darkmatter = 0.3;   // @range(0.0, 1.0, 0.01) @label("Dark matter")
const float distfading = 0.73;  // @range(0.3, 1.0, 0.005) @label("Distance fading")

// Motion
const float speed      = 0.01;  // @range(0.0, 0.05, 0.0005) @label("Drift speed")
const float rotationX  = 0.5;   // @range(-3.14, 3.14, 0.01) @label("Rotation X")
const float rotationY  = 0.8;   // @range(-3.14, 3.14, 0.01) @label("Rotation Y")
const bool  useMouse   = true;  // @label("Rotate with the mouse")
const float mouseAmount = 0.1;  // @range(0.0, 1.0, 0.01) @label("Mouse rotation amount")

// Quality
const int   samples    = 2;     // @range(1, 3, 1) @label("Anti-aliasing (samples per side, less twinkling)")
const float aaSpread   = 0.5;   // @range(0.0, 1.0, 0.05) @label("Anti-aliasing spread (pixels, lower = more twinkling)")

// Original colouring
const float brightness = 0.0015; // @range(0.0002, 0.005, 0.0001) @label("Brightness")
const float saturation = 0.85;   // @range(0.0, 1.0, 0.01) @label("Saturation (original colours)")

// Colour grade
const bool  followTheme = true; // @label("Follow Plasma theme colours")
const vec3  deepColor   = vec3(0.078, 0.086, 0.094); // @color @label("Deep colour") @theme(View.BackgroundNormal)
const vec3  midColor    = vec3(0.239, 0.682, 0.914); // @color @label("Mid colour") @theme(Selection.BackgroundNormal)
const vec3  brightColor = vec3(0.988, 0.988, 0.988); // @color @label("Bright colour") @theme(View.ForegroundNormal)
const float themeMix    = 1.0;  // @range(0.0, 1.0, 0.01) @label("Theme colours (0 = original)")
const float deepLevel   = 0.4; // @range(0.0, 1.0, 0.01) @label("Deep colour brightness (0 = black)")
const float accentAmount = 0.5; // @range(0.0, 1.0, 0.01) @label("Mid colour strength (0 = grey)")
const float midPoint    = 0.75; // @range(0.1, 0.95, 0.01) @label("Mid colour position")
const float exposure    = 1.75; // @range(0.2, 8.0, 0.05) @label("Exposure")
const float gradeGamma  = 1.4;  // @range(0.3, 4.0, 0.01) @label("Contrast (gamma)")

// Picture colours (from the profile picture "A star is born")
const vec3  dustColor   = vec3(0.663, 0.380, 0.298); // @color @label("Dust colour (copper)")
const vec3  emberColor  = vec3(0.882, 0.471, 0.255); // @color @label("Ember colour (orange glow)")
const vec3  glowColor   = vec3(0.996, 0.878, 0.780); // @color @label("Glow colour (peach core)")
const vec3  roseColor   = vec3(0.973, 0.741, 0.686); // @color @label("Rose colour")
const vec3  lilacColor  = vec3(0.694, 0.635, 0.757); // @color @label("Lilac colour")
const vec3  nebulaColor = vec3(0.443, 0.463, 0.620); // @color @label("Nebula colour (violet)")
const vec3  beamColor   = vec3(0.404, 0.545, 0.765); // @color @label("Far star colour (beam blue)")
const vec3  shadowColor = vec3(0.259, 0.231, 0.294); // @color @label("Shadow colour")
const vec3  spaceColor  = vec3(0.055, 0.067, 0.149); // @color @label("Space colour (navy hue of the darkest parts)")
const float depthHue    = 0.55;  // @range(0.0, 1.0, 0.01) @label("Star colour by depth (copper near, blue far)")
const float cloudHue    = 0.5;  // @range(0.0, 1.0, 0.01) @label("Colour clouds (slow rose and violet regions)")
const float cloudScale  = 1.8;  // @range(0.3, 6.0, 0.05) @label("Colour cloud size (higher = smaller)")
const float warmRamp    = 0.8;  // @range(0.0, 1.0, 0.01) @label("Warm ramp (violet shadows, orange glow, white core)")
const float hueBoost    = 1.5;  // @range(0.5, 2.5, 0.05) @label("Picture colour saturation")

// Finish and core effects
const float filmFinish = 1.0;  // @range(0.0, 1.0, 0.05) @label("Filmic contrast (darker blacks, ivory whites)")
const float dustArms   = 0.24; // @range(0.0, 0.6, 0.01) @label("Spiral dust lanes around the core")
const float jetLight   = 0.12;  // @range(0.0, 0.2, 0.005) @label("Blue jet from the core")
const float jetAngle   = 0.28; // @range(-1.57, 1.57, 0.01) @label("Jet tilt")
const float haloLight  = 0.03; // @range(0.0, 0.2, 0.005) @label("Copper halo around the core")

// Variety over time
const float variety     = 1.0;  // @range(0.0, 1.0, 0.01) @label("Variety over time (0 = fixed look)")
const float moodMinutes = 12.0; // @range(2.0, 60.0, 0.5) @label("Mood length (minutes per change)")

// Sky jet: the picture's blue-white beam, far away on the sky; comes and goes
const float skyJetAmount   = 0.22; // @range(0.0, 1.0, 0.01) @label("Sky jet brightness (0 = off)")
const float skyJetPresence = 0.2;  // @range(0.0, 1.0, 0.01) @label("Sky jet presence (higher = shows more often)")
const float skyJetCycle    = 0.3;  // @range(0.05, 2.0, 0.01) @label("Sky jet come-and-go rate")
const float skyJetX        = 0.2;  // @range(-0.5, 0.5, 0.01) @label("Sky jet source x (0 = centre)")
const float skyJetY        = -0.06; // @range(-0.3, 0.3, 0.01) @label("Sky jet source y (0 = centre)")
const float skyJetAngle    = 1.2;  // @range(-3.14, 3.14, 0.01) @label("Sky jet angle (radians, 1.57 = straight up)")
const float skyJetWander   = 0.8;  // @range(0.0, 3.0, 0.05) @label("Sky jet angle change between showings")
const float skyJetLength   = 0.3;  // @range(0.05, 1.0, 0.01) @label("Sky jet length (screen widths)")
const float skyJetWidth    = 1.8;  // @range(0.4, 4.0, 0.05) @label("Sky jet core width (pixels)")
const float skyJetGlow     = 30.0; // @range(2.0, 60.0, 0.5) @label("Sky jet glow width (pixels)")
const float skyJetCounter  = 0.45; // @range(0.0, 1.0, 0.01) @label("Sky jet counter-jet brightness")
const float galaxyAmount   = 0.5;  // @range(0.0, 1.0, 0.01) @label("Galaxy at the sky jet source (0 = off)")
const float galaxySize     = 0.12; // @range(0.03, 0.3, 0.005) @label("Galaxy size (screen widths)")
const float galaxyTilt     = 0.28; // @range(0.1, 1.0, 0.01) @label("Galaxy tilt (1 = face on)")

// the current mood: the hue settings after the slow variety drift
float gDepth, gCloud, gWarm, gHalo, gBlue;

// smooth 1D noise, 0..1; seed picks an independent row
float vnoise1(float x, float seed);

void setMood()
{
	float m=iTime/(60.*moodMinutes);
	float v=variety;
	gCloud=cloudHue*mix(1., .15+1.5*vnoise1(m,11.5), v);
	gWarm=clamp(warmRamp*mix(1., .7+.45*vnoise1(m,12.5), v),0.,1.);
	gDepth=clamp(depthHue*mix(1., .45+1.1*vnoise1(m,13.5), v),0.,1.);
	gHalo=haloLight*mix(1., 2.5*smoothstep(.35,.8,vnoise1(m,14.5)), v);
	gBlue=mix(.78, .58, v*smoothstep(.4,.85,vnoise1(m*.7,15.5))); // more blue in the clouds
}

float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

vec3 grade(float t)
{
	vec3 deep=deepColor*deepLevel;
	vec3 mid=mix(vec3(luma(midColor)),midColor,accentAmount);
	if (t < midPoint) return mix(deep, mid, t / midPoint);
	return mix(mid, brightColor, (t - midPoint) / (1.0 - midPoint));
}

// give base the hue of tint at the same brightness; near white the hue is
// thinned so no channel clips
vec3 tintTo(vec3 base, vec3 tint, float amount)
{
	float lb=luma(base);
	vec3 target=tint*(lb/max(luma(tint),1e-4));
	target=lb+(target-lb)*hueBoost;
	float top=max(max(target.r,target.g),target.b);
	if (top > 1.) target=lb+(target-lb)*(1.-lb)/max(top-lb,1e-4);
	target=max(target,0.);
	return mix(base, target, clamp(amount,0.,1.));
}

// hue by brightness: navy space, violet shadows, copper dust, orange glow, white core
vec3 warmHue(float t)
{
	if (t < 0.08) return mix(spaceColor, shadowColor, t / 0.08);
	if (t < 0.25) return mix(shadowColor, dustColor, (t - 0.08) / 0.17);
	if (t < 0.6) return mix(dustColor, emberColor, (t - 0.25) / 0.35);
	if (t < 0.85) return mix(emberColor, glowColor, (t - 0.6) / 0.25);
	return mix(glowColor, vec3(1.), (t - 0.85) / 0.15);
}

// hue by depth of the light along the ray: copper near, pink, lilac, blue far
vec3 depthHueColor(float d)
{
	if (d < 0.7) return mix(emberColor, roseColor, smoothstep(0.3, 0.7, d));
	if (d < 1.1) return mix(roseColor, lilacColor, (d - 0.7) / 0.4);
	return mix(lilacColor, beamColor, smoothstep(1.1, 1.6, d));
}

float hash3(vec3 p)
{
	p=fract(p*0.3183099+.1);
	p*=17.0;
	return fract(p.x*p.y*p.z*(p.x+p.y+p.z));
}

float vnoise(vec3 x)
{
	vec3 i=floor(x), f=fract(x);
	f=f*f*(3.-2.*f);
	return mix(mix(mix(hash3(i),hash3(i+vec3(1,0,0)),f.x),
	               mix(hash3(i+vec3(0,1,0)),hash3(i+vec3(1,1,0)),f.x),f.y),
	           mix(mix(hash3(i+vec3(0,0,1)),hash3(i+vec3(1,0,1)),f.x),
	               mix(hash3(i+vec3(0,1,1)),hash3(i+vec3(1,1,1)),f.x),f.y),f.z);
}

// Kali's view rotation: a1 in the x-z plane, then a2 in the x-y plane
vec3 viewRot(vec3 v, float a1, float a2)
{
	v.xz*=mat2(cos(a1),sin(a1),-sin(a1),cos(a1));
	v.xy*=mat2(cos(a2),sin(a2),-sin(a2),cos(a2));
	return v;
}

void camera(vec2 fragCoord, out vec3 dir, out vec3 from)
{
	//get coords and direction
	vec2 uv=fragCoord.xy/iResolution.xy-.5;
	uv.y*=iResolution.y/iResolution.x;
	dir=vec3(uv*zoom,1.);
	float time=iTime*speed+.25;

	//rotation; the original added iMouse/iResolution*2, which is 1.0 with the
	//cursor in the centre, so that 1.0 is kept and only the offset is scaled.
	//The mouse turns only the view direction: the original also swung the
	//camera position round the origin, by a radius that grows with iTime, so
	//after an hour a small cursor move jumped the view by several tiles
	float a1=rotationX+1.;
	float a2=rotationY+1.;
	from=viewRot(vec3(1.,.5,0.5)+vec3(time*2.,time,-2.),a1,a2);
	if (useMouse) {
		vec2 m=(iMouse.xy/iResolution.xy-.5)*2.*mouseAmount;
		a1+=m.x;
		a2+=m.y;
	}
	dir=viewRot(dir,a1,a2);
}

// The tiling fold has zeros on a lattice; the ray passing near one gives the
// big bright core. Find the nearest one analytically.
// xy = position relative to the core, turned so the jet points along +y;
// z = how visible that core is (0..1).
vec3 coreFrame(vec2 fc)
{
	vec3 eye, forward, right;
	camera(iResolution.xy*.5, forward, eye);
	camera(iResolution.xy*vec2(1.5,.5), right, eye);
	right=(right-forward)/zoom;
	vec3 up=cross(forward,right);

	float last=.5*(.1+float(volsteps-1)*stepsize);
	float h=min(.5,.5*(.05+last));
	vec3 e=vec3(tile)-mod(eye+h*forward,vec3(2.*tile));
	float z=h+dot(e,forward);
	vec2 centre=vec2(dot(e,right),dot(e,up));

	vec2 uv=(fc-.5*iResolution.xy)/iResolution.x;
	vec2 q=(uv*zoom*z-centre)/.38;

	vec3 b=abs(e)/tile;
	float edge=max(b.x,max(b.y,b.z));
	float vis=1.-smoothstep(.72,.98,edge);
	vis*=smoothstep(.18,.42,z);
	vis*=1.-smoothstep(.62,.95,z);
	vis*=1.-smoothstep(last-.12,last,z);

	vec2 axis=vec2(sin(jetAngle),cos(jetAngle));
	vec2 side=vec2(axis.y,-axis.x);
	return vec3(dot(q,side),dot(q,axis),vis);
}

// smooth 1D noise, 0..1; seed picks an independent row
float vnoise1(float x, float seed)
{
	float i=floor(x), f=fract(x);
	return mix(hash3(vec3(i,seed,1.)), hash3(vec3(i+1.,seed,1.)), f*f*(3.-2.*f));
}

// A far spiral round the jet source, the jet on its axis: two copper arms
// with a dark lane on one edge and pink knots, and a round white bulge.
// u = radians along the jet from the source, w = radians across it.
vec3 galaxy(float u, float w)
{
	float R=galaxySize*zoom;
	vec2 q=vec2(w, u/galaxyTilt)/R;          // in the disc plane
	float r=length(q);
	if (r>3.) return vec3(0.);
	float rb=length(vec2(u,w))/R;            // the bulge is round on the sky
	float inner=smoothstep(.04,.2,r);        // no arms inside the bulge
	float sp=r>1e-4 ? atan(q.y,q.x)-1.6*log(r) : 0.; // two logarithmic arms
	float arm=pow(.5+.5*cos(2.*sp),2.);
	float lane=pow(.5+.5*cos(2.*sp+.9),6.);
	float k=min(arm*(.4+.8*vnoise(vec3(q*5.,2.3))),1.);
	float disc=exp(-2.2*r)*inner;
	vec3 c=mix(dustColor,emberColor,arm)*disc*(.12+.6*k);
	c*=1.-.75*lane*inner;
	c+=roseColor*disc*pow(k,6.)*.6;          // pink knots in the arms
	float bulge=exp(-rb*rb*35.);
	c+=mix(glowColor,vec3(1.),bulge)*bulge;
	return c*galaxyAmount;
}

// The picture's blue-white jet. A far object fixed on the sky: it turns
// with the mouse like the stars but does not drift. Dimmer counter-jet, knots
// that creep outward, a small hot source. It fades in and out over minutes
// along the camera's path; the screen width is a seed, so screens of another
// size do not show it at the same time. Also draws the galaxy.
vec3 skyJet(vec3 dir)
{
	float T=iTime*speed;
	float seed=floor(iResolution.x/64.)*1.37;
	float vis=smoothstep(.8-.4*skyJetPresence,.9-.4*skyJetPresence,vnoise1(T*skyJetCycle+seed,.5));
	if (vis<=0.) return vec3(0.);

	float b1=rotationX+1., b2=rotationY+1.;  // the view without the mouse
	float ang=skyJetAngle+(vnoise1(T*skyJetCycle*.5+seed,3.5)-.5)*skyJetWander;
	vec2 at=vec2(skyJetX,skyJetY)+variety*(vec2(vnoise1(T*skyJetCycle*.5+seed,5.5),vnoise1(T*skyJetCycle*.5+seed,6.5))-.5)*vec2(.5,.25);
	vec3 src=normalize(viewRot(vec3(at*zoom,1.),b1,b2)); // the source moves slowly between showings
	vec3 tng=viewRot(vec3(cos(ang),sin(ang),0.),b1,b2);
	tng=normalize(tng-src*dot(tng,src));
	vec3 nrm=cross(src,tng);
	vec3 d=normalize(dir);
	float px=zoom/iResolution.x;              // radians per pixel
	float along=atan(dot(d,tng),dot(d,src));  // radians from the source
	float across=dot(d,nrm)/px;               // pixels from the axis
	float al=abs(along)/(skyJetLength*zoom);     // in jet lengths
	float spread=1.+al*1.5;                   // the jet widens outward
	float core=exp(-.5*across*across/(skyJetWidth*skyJetWidth*spread*spread));
	float halo=exp(-abs(across)/(skyJetGlow*spread));
	float knots=.55+.45*vnoise1(al*5.-T*4.,along>0.?7.5:9.5);
	knots=mix(1.,knots,smoothstep(0.,.15,al));
	float fall=exp(-al)*knots*mix(skyJetCounter,1.,smoothstep(-2.*px,2.*px,along));
	float r=length(vec2(along/px,across));    // pixels from the source
	float hot=.7*exp(-r/4.)+.1*exp(-r/(skyJetGlow*4.));
	vec3 c=skyJetAmount*(vec3(.88,.94,1.)*(core*fall+hot)+beamColor*(halo*fall*.35));
	if (galaxyAmount > 0.) c+=galaxy(along,across*px);
	return c*vis;
}

// slow colour clouds in the volume, 0..1; smooth, so one lookup per pixel
float cloudField(vec2 fragCoord)
{
	vec3 dir, from;
	camera(fragCoord, dir, from);
	vec3 q=(from+dir*.8)*cloudScale;
	return vnoise(q)*.65+vnoise(q*2.3+7.1)*.35;
}

vec3 render(vec2 fragCoord, float n)
{
	vec3 dir, from;
	camera(fragCoord, dir, from);

	//volumetric rendering
	float s=0.1,fade=1.;
	vec3 v=vec3(0.);
	float haze=0.,light=0.,depth=0.;
	for (int r=0; r<volsteps; r++) {
		vec3 p=from+s*dir*.5;
		p = abs(vec3(tile)-mod(p,vec3(tile*2.))); // tiling fold
		float pa,a=pa=0.;
		for (int i=0; i<iterations; i++) {
			p=abs(p)/dot(p,p)-formuparam; // the magic formula
			a+=abs(length(p)-pa); // absolute sum of average change
			pa=length(p);
		}
		float dm=max(0.,darkmatter-a*a*.001); //dark matter
		a*=a*a; // add contrast
		if (r>6) fade*=1.-dm; // dark matter, don't render near
		v+=fade;
		vec3 c=vec3(s,s*s,s*s*s*s)*a*brightness*fade;
		v+=c; // coloring based on distance
		float l=luma(c);
		haze+=fade; light+=l; depth+=l*s; // how much star light, and how deep
		fade*=distfading; // distance fading
		s+=stepsize;
	}
	v=mix(vec3(length(v)),v,saturation); //color adjust
	vec3 original=v*.01;

	//colour grade: brightness onto deep -> mid -> bright
	float lum=luma(original);
	float t=pow(clamp(1.-exp(-lum*exposure),0.,1.),gradeGamma);
	vec3 themed=grade(t);

	//picture hues, each at the same brightness
	themed=tintTo(themed, warmHue(t), gWarm);
	if (cloudHue > 0.) {
		vec3 cloud=mix(roseColor, nebulaColor, smoothstep(.45, .65, n));
		cloud=mix(cloud, beamColor, smoothstep(gBlue, gBlue+.12, n));
		float region=smoothstep(.3, .5, n);
		float warmCore=1.-smoothstep(.55,.9,t); // bright parts stay warm
		themed=tintTo(themed, cloud, gCloud*region*warmCore);
	}
	if (depthHue > 0.) {
		float d=depth/max(light,1e-6);
		float starFrac=light/(light+haze*.6+1e-6);
		float keepCore=1.-smoothstep(.75,.95,t); // the core stays white-hot
		themed=tintTo(themed, depthHueColor(d), gDepth*smoothstep(.05,.6,starFrac)*keepCore);
	}

	return mix(original,themed,themeMix);
}

void mainImage( out vec4 fragColor, in vec2 fragCoord )
{
	//the far stars are smaller than a pixel and twinkle as the view drifts;
	//average samples x samples points spread over aaSpread of a pixel
	setMood();
	float n=cloudHue > 0. ? cloudField(fragCoord) : 0.;
	vec3 col=vec3(0.);
	for (int j=0; j<samples; j++) {
		for (int i=0; i<samples; i++) {
			col+=render(fragCoord+((vec2(i,j)+.5)/float(samples)-.5)*aaSpread, n);
		}
	}
	vec3 base=col/float(samples*samples);
	vec3 c=clamp(base,0.,1.);

	if (filmFinish > 0.) {
		float y=luma(c);
		c*=1.-.36*filmFinish*(1.-smoothstep(.055,.245,y)); // darker toe
		c=mix(c,vec3(1.,.978,.948),.64*filmFinish*smoothstep(.67,.865,y)); // ivory shoulder
	}

	if (dustArms>0. || jetLight>0. || gHalo>0.) {
		vec3 k=coreFrame(fragCoord);
		if (k.z>0.) {
			if (dustArms>0.) {
				// inclined two-arm spiral: dark lanes with a lit copper edge
				vec2 p=k.xy*vec2(1.,3.4);
				float r2=dot(p,p);
				float r=sqrt(r2);
				vec2 a=vec2(p.x*p.x-p.y*p.y,2.*p.x*p.y)/max(r2,1e-6);
				float cl=cloudHue>0. ? n : .5;
				float phase=11.*r-1.55+1.15*(cl-.5);
				vec2 rot=vec2(cos(phase),sin(phase));
				float wave=dot(a,rot);
				float sd=dot(a,vec2(-rot.y,rot.x));
				float disc=smoothstep(.028,.072,r)*(1.-smoothstep(.16,.34,r));
				float lane=smoothstep(.44,.96,wave);
				float rim=smoothstep(.05,.64,wave)*(1.-lane)*smoothstep(-.1,.45,sd);
				float strength=dustArms*k.z*disc*(1.-smoothstep(.48,.82,luma(c)));
				c*=1.-strength*lane;
				c+=strength*.24*rim*emberColor*(1.-c);
			}
			if (gHalo>0.) {
				float r2=dot(k.xy,k.xy);
				vec3 scatter=emberColor*exp2(-135.*r2)+.28*roseColor*exp2(-24.*r2);
				c+=gHalo*k.z*(1.-exp2(-720.*r2))*scatter*(1.-c);
			}
			if (jetLight>0.) {
				float y=k.y, h=abs(y);
				float x=k.x/(.0035+.016*h);
				float env=smoothstep(.012,.048,h)*(1.-smoothstep(.085,.31,h));
				env*=mix(.24,1.,smoothstep(-.025,.025,y)); // fainter counter-jet
				vec3 ice=mix(beamColor,vec3(1.),.58);
				c+=jetLight*k.z*env*(ice*exp2(-x*x)+.42*beamColor*exp2(-.065*x*x))*(1.-c);
			}
		}
	}

	if (skyJetAmount+galaxyAmount > 0.) {
		// far away behind the star field; screen blend
		vec3 dirC, fromC;
		camera(fragCoord, dirC, fromC);
		vec3 farLight=skyJet(dirC);
		c=1.-(1.-c)*(1.-min(farLight,vec3(1.)));
	}

	if (filmFinish > 0.) {
		// fixed dither against banding in dark gradients, +/- half a level
		vec2 px=floor(fragCoord);
		c+=filmFinish*(fract(52.9829189*fract(dot(px,vec2(.06711056,.00583715))))-.5)/255.;
	}

	fragColor = vec4(mix(base,clamp(c,0.,1.),themeMix),1.);
}
