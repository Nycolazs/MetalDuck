import { useEffect, useRef, useState } from 'react';
import BlurText from './reactbits/BlurText';
import CountUp from './reactbits/CountUp';
import Magnet from './reactbits/Magnet';
import MetallicPaint from './reactbits/MetallicPaint';
import PixelTransition from './reactbits/PixelTransition';
import ShapeGrid from './reactbits/ShapeGrid';
import ShinyText from './reactbits/ShinyText';
import SpecularButton from './reactbits/SpecularButton';
import SpotlightCard from './reactbits/SpotlightCard';
import FrameDemo from './FrameDemo';

const DOWNLOAD = 'https://github.com/Nycolazs/MetalDuck/releases/latest';
const REPO = 'https://github.com/Nycolazs/MetalDuck';
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

function DownloadButton({ label }: { label: string }) {
  return (
    <Magnet padding={60} magnetStrength={4} maxOffset={10}>
      <SpecularButton
        size="lg"
        radius={28}
        baseColor="#8f98a5"
        lineColor="#ffffff"
        textColor="#14171c"
        tint="#e4e8ee"
        tintOpacity={0.92}
        intensity={1.2}
        idleIntensity={0.45}
        autoAnimate={!reducedMotion}
        aria-label={`${label} (opens the GitHub release)`}
        onClick={() => window.location.assign(DOWNLOAD)}
      >
        {label}
      </SpecularButton>
    </Magnet>
  );
}

const uses = [
  { name: 'Films and anime', text: 'At 30 fps, camera pans judder on a fast screen. The Anime profile fills the gaps up to 120.', capture: 30, multiplier: 4 },
  { name: 'Games', text: 'For a game that holds 60 fps but not 120. It needs no support from the game, because MetalDuck only looks at the finished picture.', capture: 60, multiplier: 2 },
  { name: 'Streams and video', text: 'Lifts 30 fps streams and recordings to 60, with light sharpening for compressed video.', capture: 30, multiplier: 2 }
];

const features = [
  ['Artifact guard', 'When a scene moves too fast to follow, MetalDuck stays closer to the real frames instead of drawing a bad guess. Choose Off, Balanced or Strong.'],
  ['Your own profiles', 'Start from Anime, Games or Video, change what you like, and save it as your own.'],
  ['Dynamic resolution', 'Lowers the render scale when your Mac falls behind, and raises it again when there is headroom.'],
  ['Live monitor', 'See capture, output and generated frame rates, CPU load and memory while it runs.'],
  ['Stays out of the way', 'The overlay follows the window, works in full screen, and lets every click through to the app below.'],
  ['Private by design', 'Everything runs on your Mac. Nothing is recorded to disk or sent anywhere.']
];

const start = [
  ['Allow Screen Recording', 'macOS asks the first time. It is how any app sees another window.'],
  ['Pick a profile and a window', 'Or choose a whole display. The profile sets everything else.'],
  ['Press Start', 'The smoother picture appears over the original. Keep watching or playing as usual.']
];

const steps = [
  { title: 'Capture', tech: 'ScreenCaptureKit', text: 'MetalDuck watches the window you chose and keeps each new frame, with the time it appeared.', color: 'rgba(90, 162, 255, 0.22)' },
  { title: 'Follow the motion', tech: 'Vision and Metal', text: 'It compares two real frames and works out how each part of the picture moved between them.', color: 'rgba(90, 162, 255, 0.22)' },
  { title: 'Build the frames between', tech: 'Metal', text: 'Every part is moved to where it should be at that moment, taking hidden background from the frame that shows it.', color: 'rgba(255, 122, 46, 0.22)' },
  { title: 'Upscale and show', tech: 'MetalFX', text: 'The finished frame is scaled to your screen and drawn in the overlay, in step with the display.', color: 'rgba(255, 122, 46, 0.22)' }
];

const limits = [
  ['The picture runs a little behind', 'The next real frame has to arrive before the ones in between can be drawn. For 30 fps video that is roughly 105 to 120 ms, so it suits watching more than competitive play.'],
  ['Very fast action is harder', 'Motion is estimated from the picture alone, so quick, chaotic scenes can still show small artifacts around moving edges.'],
  ['Covered windows may pause', 'Video keeps playing under the overlay, but some page animations stop when their window is covered.'],
  ['Protected video shows black', "Some DRM-protected players can't be captured by any app, MetalDuck included."]
];

const faqs = [
  ['Which Macs does it run on?', 'Any Mac with Apple silicon (M1 or later) and macOS 15 or later. A 120 Hz display shows the most benefit, and 2× generation also helps on a 60 Hz screen when the source is 30 fps.'],
  ["macOS says it can't check the app. How do I open it?", 'MetalDuck isn\'t notarized by Apple yet. Open the disk image, drag MetalDuck to Applications and open it once. When macOS stops it, go to System Settings, then Privacy & Security, and click Open Anyway next to MetalDuck.'],
  ['Why does it ask for Screen Recording?', "That is how any app reads another window's picture on macOS. Without it the capture stays empty. Nothing is recorded to disk or sent anywhere."],
  ['How do I stop it if the overlay covers everything?', 'Press Control-Option-Command-Escape. It always stops scaling, from any app. You can also set your own shortcut, or use Stop in the menu bar.'],
  ['Is it really free?', 'Yes. MetalDuck is open source under the MIT license. The code, the issues and every release are on GitHub.']
];

function Header() {
  const [open, setOpen] = useState(false);
  const header = useRef<HTMLElement>(null);
  const toggle = useRef<HTMLButtonElement>(null);

  // On phones the section links live in a menu. Escape or a tap outside closes it.
  useEffect(() => {
    if (!open) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return;
      setOpen(false);
      toggle.current?.focus();
    };
    const onPointer = (event: PointerEvent) => {
      if (!header.current?.contains(event.target as Node)) setOpen(false);
    };
    document.addEventListener('keydown', onKey);
    document.addEventListener('pointerdown', onPointer);
    return () => {
      document.removeEventListener('keydown', onKey);
      document.removeEventListener('pointerdown', onPointer);
    };
  }, [open]);

  const close = () => setOpen(false);

  return (
    <header className="nav" ref={header}>
      <a className="brand" href="#top" aria-label="MetalDuck home" onClick={close}>
        <img src="/assets/duck.png" alt="" width="34" height="34" />
        <span>MetalDuck</span>
      </a>
      <nav id="site-menu" aria-label="Sections" data-open={open || undefined}>
        <a href="#uses" onClick={close}>What it's for</a>
        <a href="#features" onClick={close}>Features</a>
        <a href="#how" onClick={close}>How it works</a>
        <a href="#faq" onClick={close}>FAQ</a>
      </nav>
      <a className="nav-download" href={DOWNLOAD}>Download</a>
      <button
        ref={toggle}
        className="nav-toggle"
        type="button"
        aria-label="Menu"
        aria-expanded={open}
        aria-controls="site-menu"
        onClick={() => setOpen(o => !o)}
      >
        <svg viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
          <path d={open ? 'M6 6l12 12M18 6L6 18' : 'M4 7h16M4 12h16M4 17h16'} />
        </svg>
      </button>
    </header>
  );
}

export default function App() {
  return (
    <>
      <a className="skip" href="#main">Skip to content</a>

      <Header />

      <main id="main">
        <section className="hero" id="top">
          <ShapeGrid
            className="hero-grid"
            shape="square"
            cellSize={44}
            direction="diagonal"
            speed={0.25}
            lineColor="rgba(221, 225, 231, 0.07)"
            hoverColor="#5aa2ff"
            hoverFillColor="#5aa2ff"
            fillOpacity={0.12}
            trail={0.5}
            glow={0.3}
            radius={3}
            paused={reducedMotion}
          />
          <div className="hero-copy">
            <div className="h1" role="heading" aria-level={1}>
              <BlurText
                text="Smoother, sharper video and games on your Mac."
                animateBy="words"
                direction="top"
                delay={70}
                trigger="load"
              />
            </div>
            <p className="lede">
              MetalDuck adds the missing frames to whatever is on your screen and upscales the picture. It works
              with any window, from films and anime to games.
            </p>
            <div className="actions">
              <DownloadButton label="Download for Mac" />
              <a className="ghost" href={REPO}>Read the source</a>
            </div>
            <p className="fine">Free and open source. For Apple silicon Macs on macOS 15 or later.</p>
          </div>
          <div className="hero-metal" aria-hidden="true">
            <MetallicPaint
              imageSrc="/assets/duck-mask.png"
              color="#e9edf2"
              scale={0.78}
              speed={0.7}
              mouseTilt={0.6}
              paused={reducedMotion}
            />
          </div>
        </section>

        <section className="demo-section" aria-label="Frame generation demo">
          <FrameDemo />
        </section>

        <section id="uses" aria-labelledby="uses-title">
          <div className="section-head">
            <h2 id="uses-title">For what you watch and play</h2>
            <p>There is a built-in profile for each. The sum on the right is the most frames it captures a second, times the multiplier: the rate you see.</p>
          </div>
          <ul className="use-list">
            {uses.map(u => (
              <li key={u.name}>
                <h3>{u.name}</h3>
                <p>{u.text}</p>
                <span className="use-math">
                  {u.capture} × {u.multiplier} ={' '}
                  <b>
                    <CountUp mode="count" from={u.capture} to={u.capture * u.multiplier} duration={1.4} suffix=" fps" />
                  </b>
                </span>
              </li>
            ))}
          </ul>
        </section>

        <section id="features" aria-labelledby="features-title">
          <div className="section-head">
            <h2 id="features-title">Smoother motion, sharper picture</h2>
          </div>
          <div className="jobs">
            <SpotlightCard className="job" spotlightColor="rgba(255, 122, 46, 0.22)">
              <h3>Frame generation</h3>
              <p>Draws one, two or three new frames between every pair of real ones, so motion looks fluid instead of stepping. 2×, 3× or 4×.</p>
            </SpotlightCard>
            <SpotlightCard className="job" spotlightColor="rgba(90, 162, 255, 0.22)">
              <h3>Upscaling</h3>
              <p>Uses Apple's MetalFX to scale a smaller window up to your screen, with sharpening you control.</p>
            </SpotlightCard>
          </div>
          <ul className="feature-list">
            {features.map(([title, text]) => (
              <li key={title}>
                <h3>{title}</h3>
                <p>{text}</p>
              </li>
            ))}
          </ul>
        </section>

        <section aria-labelledby="start-title">
          <div className="section-head">
            <h2 id="start-title">Running in a minute</h2>
          </div>
          <ol className="start-list">
            {start.map(([title, text], i) => (
              <li key={title}>
                <span className="step-number">{i + 1}</span>
                <h3>{title}</h3>
                <p>{text}</p>
              </li>
            ))}
          </ol>
        </section>

        <section className="app" aria-labelledby="app-title">
          <div className="section-head">
            <h2 id="app-title">One window for everything</h2>
            <p>The controls and a live monitor share the same window. The picture itself appears in an overlay over the source, and clicks pass straight through to it.</p>
          </div>
          <div className="screens">
            <figure>
              <img src="/assets/app-controls.png" alt="MetalDuck's control window with the Anime profile: capture, frame generation, artifact guard, scaling and dynamic resolution" width="1800" height="1035" loading="lazy" />
              <figcaption>Every setting on one page, with the result spelled out: 30 × 4 = 120 fps.</figcaption>
            </figure>
            <figure className="screen-side">
              <img src="/assets/app-monitor.png" alt="MetalDuck's Monitor page, with frame rate and CPU charts, pipeline health and an event log" width="1800" height="973" loading="lazy" />
              <figcaption>The Monitor charts capture, output and generated frame rates, CPU and memory, and shows how each frame was made.</figcaption>
            </figure>
          </div>
        </section>

        <section className="how" id="how" aria-labelledby="how-title">
          <div className="section-head">
            <h2 id="how-title">How a frame gets made</h2>
            <p>MetalDuck never gets motion vectors from the app it watches. It works the motion out from the picture, which is why it runs with anything you can see on screen.</p>
          </div>
          <ol className="pipeline">
            {steps.map((step, i) => (
              <li key={step.title}>
                <SpotlightCard className="step" spotlightColor={step.color}>
                  <span className={`step-number ${i >= 2 ? 'is-generated' : ''}`}>{i + 1}</span>
                  <h3>{step.title}</h3>
                  <p>{step.text}</p>
                  <span className="tech">{step.tech}</span>
                </SpotlightCard>
              </li>
            ))}
          </ol>
        </section>

        <section className="limits" id="limits" aria-labelledby="limits-title">
          <div className="section-head">
            <h2 id="limits-title">Good to know</h2>
            <p>MetalDuck works from the finished picture, not from inside the app. These are the trade-offs.</p>
          </div>
          <ul className="limit-list">
            {limits.map(([title, text]) => (
              <li key={title}>
                <h3>{title}</h3>
                <p>{text}</p>
              </li>
            ))}
          </ul>
        </section>

        <section className="faq" id="faq" aria-labelledby="faq-title">
          <h2 id="faq-title">Questions</h2>
          {faqs.map(([q, a]) => (
            <details key={q}>
              <summary>{q}</summary>
              <p>{a}</p>
            </details>
          ))}
        </section>

        <section className="closing" aria-labelledby="closing-title">
          <PixelTransition
            className="closing-pixels"
            firstContent={<img src="/assets/duck.png" alt="" />}
            secondContent={<img src="/assets/icon.png" alt="The MetalDuck app icon" />}
            gridSize={14}
            pixelColor="#dde1e7"
            pattern="dither"
            animationStepDuration={0.45}
            aspectRatio="100%"
          />
          <h2 id="closing-title">
            <ShinyText text="Give your Mac a smoother picture." color="#ffffff" shineColor="#9fc7ff" speed={3.2} />
          </h2>
          <DownloadButton label="Download MetalDuck" />
          <p className="fine">Requires an Apple silicon Mac with macOS 15 or later.</p>
        </section>
      </main>

      <footer className="footer">
        <span>MetalDuck is open source under the MIT license.</span>
        <a href={REPO}>GitHub</a>
        <a href={`${REPO}/releases`}>Releases</a>
        <a href={`${REPO}/issues`}>Report a problem</a>
        <a href="https://reactbits.dev">Animations from React Bits</a>
      </footer>
    </>
  );
}
