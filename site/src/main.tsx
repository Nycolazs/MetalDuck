import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import App from './App';
import './styles.css';

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>
);

// A browser can take WebGL away from a page (GPU reset, too many open tabs) and then paints
// the canvas as a white box. Hide it: the button keeps its plain fill, and the hero shows
// the still duck instead of the metal one.
document.addEventListener(
  'webglcontextlost',
  event => {
    const canvas = event.target as HTMLCanvasElement;
    canvas.style.display = 'none';
    canvas.closest('.hero-metal')?.classList.add('is-still');
  },
  true
);
if (!document.createElement('canvas').getContext('webgl2')) document.documentElement.classList.add('no-webgl');
