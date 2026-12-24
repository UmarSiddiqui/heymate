// Builds /alternatives and one landing page per product people compare HeyMate with.
// Run from website/: node scripts/build-alternatives.mjs
// Facts about other products must cite a source in `sources` and carry the check date.

import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const origin = 'https://sayheymate.com';
const checked = '2026-12-20';
const checkedLabel = '20 December 2026';
const dmg = 'https://github.com/UmarSiddiqui/heymate/releases/latest/download/HeyMate.dmg';
const repo = 'https://github.com/UmarSiddiqui/heymate';

const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const strip = s => String(s).replace(/<[^>]+>/g, '');

const apple = '<svg viewBox="0 0 16 19" width="15" height="18" aria-hidden="true"><path fill="currentColor" d="M13.3 10.1c0-2.3 1.9-3.5 2-3.6-1.1-1.6-2.8-1.8-3.4-1.9-1.4-.1-2.8.9-3.6.9-.7 0-1.9-.8-3.2-.8C3.5 4.7 2 5.6 1.2 7.1c-1.7 3-.4 7.3 1.1 9.6.8 1.1 1.7 2.5 2.9 2.4 1.2-.1 1.6-.8 3-.8s1.8.8 3.1.8c1.2 0 2-1.1 2.8-2.3.9-1.4 1.3-2.6 1.3-2.7-.1 0-2.1-.9-2.1-4zM11.2 3.1c.7-.8 1.1-1.9 1-3-.9.1-2.1.7-2.8 1.5-.6.7-1.2 1.8-1 2.9 1 .1 2.1-.5 2.8-1.4z"/></svg>';

// What HeyMate does, shared by every page. Each page picks the ones that matter for its comparison.
const feature = {
  ask: ['Ask out loud', 'Hold <span class="keys"><kbd>⌃</kbd><kbd>⌥</kbd></span>, ask about anything on screen, let go. HeyMate answers in a voice, not a wall of text.'],
  draw: ['Answers you can see', 'Diagrams, photo timelines and 3D models drawn right over your desktop, so you get the picture, not just the paragraph.'],
  point: ['Points at the next click', 'Step-by-step guidance in any app or website. It points, waits while you try, then checks the screen again before the next step.'],
  drive: ['Drives your apps', '“Open Notes and make a packing list.” HeyMate clicks and types for you, on screen where you can watch, and you can take over any time.'],
  ask_first: ['Asks before it acts', 'Sending, deleting, paying and passwords always wait for your yes. Password fields are blacked out of every screenshot.'],
  byo: ['Your AI, your bill', 'Sign in with ChatGPT (Codex) or Claude, or point it at any compatible API, including a model running on your own Mac. HeyMate adds no fee.'],
  notch: ['Lives in the notch', 'Music, a file shelf with AirDrop, clipboard history, timers, calendar, battery, volume and brightness. Macs without a notch get a top-center pill.'],
  dictate: ['Hold fn to dictate', 'Hold fn and speak into the field you are typing in. Parakeet runs on your Mac on Apple silicon, with smart or literal style and words it learns.'],
  mates: ['Background tasks', 'Hand longer jobs to HeyMate and keep working. Optional specialist mates can run routines, with a plan you approve first.'],
  local: ['Stays on your Mac', 'Chats, memory and routines live in a folder on your Mac. There is no HeyMate account and no HeyMate server holding your chats.'],
  open: ['Open source, MIT', 'Every line is on GitHub. Read it, build it yourself, or send a fix. Releases are signed with Apple Developer ID and notarized.'],
  voice: ['Voices that run locally', 'Speaking and listening run on your Mac on Apple silicon. ElevenLabs is optional if you want a studio voice.'],
};

const sharedFaq = {
  free: ['Is HeyMate really free?', 'Yes. HeyMate is MIT licensed and has no subscription. You connect an AI you already use (ChatGPT through Codex, Claude, or a compatible API), and that provider’s own limits or charges apply. Optional extras like ElevenLabs voices bill you directly.'],
  macs: ['Which Macs does it run on?', 'macOS 14.2 or later, on Apple silicon and Intel. On Macs without a notch it sits in a small pill at the top center of the screen. Local voices and Parakeet dictation need Apple silicon; Intel Macs use the built-in Mac voice and Apple Speech.'],
  private: ['What leaves my Mac?', 'Your question and, when it needs one, a screenshot go to the AI provider you chose. Chats, memory and settings stay in a local folder. Password fields are blacked out of screenshots. Usage counts, never your content, are shared unless you switch them off on the first screen, and in the EU and UK only if you say yes.'],
  install: ['How do I install it?', `Download <a href="${dmg}">HeyMate.dmg</a> and drag it into Applications, or run <code>brew install umarsiddiqui/tap/heymate</code>. Then connect your AI in Brain and hold Control + Option to ask your first question.`],
};

const pages = [
  {
    slug: 'skydive',
    name: 'Skydive',
    vendor: 'OpenAI',
    title: 'Free, Open-Source Skydive Alternative for Mac | HeyMate',
    description: 'Like ChatGPT Skydive, HeyMate sees your screen, talks back, points, draws and drives your Mac apps. It is free, MIT licensed, runs on macOS 14.2+ including Intel, and uses the AI you already pay for.',
    card: 'OpenAI’s screen-controlling mode in the ChatGPT Mac app, for Pro and Business Premium plans.',
    eyebrow: 'Skydive alternative · Free and open source',
    h1: 'Skydive-style help on your Mac, without the Pro plan.',
    lede: 'OpenAI’s Skydive lets ChatGPT watch your screen and work your apps, if you pay for Pro or Business Premium. HeyMate does the same kind of job for free. Hold <span class="keys"><kbd>⌃</kbd><kbd>⌥</kbd></span>, ask out loud, and it answers by voice, points at the next click, draws the explanation, or takes the wheel when you say so.',
    hero: { kind: 'consent', img: 'capcut-drive', app: 'CapCut', ask: '“Can you tighten the intro of this video?”', reply: 'Sure. Can I take the wheel for this?', alt: 'CapCut video editor with HeyMate asking permission before it edits the clip.' },
    rows: [
      ['Price', 'Free. MIT licensed, no HeyMate subscription.', 'Comes with ChatGPT Pro (from $100 a month, billed annually) or Business Premium. Not included in Plus or Business Standard.'],
      ['The AI behind it', 'Your choice: ChatGPT through Codex, Claude, or any compatible API, including a local model.', 'OpenAI’s models. Skydive time comes out of the same allowance as ChatGPT Work and Codex.'],
      ['Macs', 'macOS 14.2 or later, Apple silicon and Intel.', 'Inside the ChatGPT Mac app. Windows is “coming soon.”'],
      ['Talks back', 'Yes. Spoken answers, with local voices on Apple silicon.', 'Answers in text. Reviewers note it “can’t verbally respond yet.”'],
      ['Shows you', 'Draws diagrams, photo timelines and 3D models over your desktop, and points at the next click.', 'Can point at where to click during a walkthrough.'],
      ['Clicks and types', 'Yes, by voice, in front of you. Sending, deleting and paying always ask first. Take over any time.', 'Yes. Pauses before sending messages or deleting files, and steps back when you move the mouse.'],
      ['Where it works', 'Anywhere you can download a Mac app.', 'Pro users in the EEA, UK and Switzerland were still waiting at launch.'],
      ['Source code', 'Public on GitHub.', 'Closed.'],
    ],
    features: ['ask', 'drive', 'ask_first', 'draw', 'byo', 'open'],
    theirWin: {
      head: 'When Skydive is the better pick',
      body: 'If you already pay for ChatGPT Pro, Skydive is built in and runs on models OpenAI tuned for using a computer. It watches a live feed of the whole desktop, which can suit long, many-app tasks. OpenAI also published safety testing for it. Try the same task in both and keep whichever finishes it with fewer corrections.',
    },
    faq: [
      ['Can I use my ChatGPT account with HeyMate?', 'Yes. HeyMate signs in through Codex, so it runs on what your ChatGPT plan already includes for Codex. You do not need Pro just to use HeyMate. You can also switch to Claude or another provider in Brain at any time.'],
      ['Is HeyMate the same as Skydive?', 'No. They are separate products from separate teams, and results depend on the model you connect. HeyMate leans on talking you through things and showing answers visually, and it can also click and type when you ask.'],
      sharedFaq.free, sharedFaq.macs, sharedFaq.private,
    ],
    sources: [
      ['Zapier: What is OpenAI Skydive?', 'https://zapier.com/blog/openai-skydive/'],
      ['Deb Szabo: ChatGPT Skydive on Mac, setup and usage', 'https://www.debszabo.com/blog/chatgpt-skydive'],
    ],
    related: ['sky', 'heyclicky'],
  },
  {
    slug: 'heyclicky',
    name: 'HeyClicky',
    vendor: 'HeyClicky',
    title: 'Free, Open-Source HeyClicky Alternative for Mac | HeyMate',
    description: 'HeyMate is a free, open-source alternative to HeyClicky for Mac. Ask about anything on screen, hear the answer, see it drawn, and let it work your apps, with no monthly plan or daily cap from HeyMate.',
    card: 'The AI buddy that sits by your cursor on Mac and Windows, with Free, Pro and Max plans.',
    eyebrow: 'HeyClicky alternative · Free and open source',
    h1: 'The open-source HeyClicky alternative.',
    lede: 'Love the idea of an AI buddy that sees your screen and points the way? HeyMate is the free, open-source take on it for Mac. Hold <span class="keys"><kbd>⌃</kbd><kbd>⌥</kbd></span>, ask about anything, and it talks you through it, points at the next click and draws the answer. You bring the AI, so there is no plan to pick and no daily limit from us.',
    hero: { kind: 'mac', img: 'camera', ask: '“Where does the camera connect?”', reply: 'This one, CAM/DISP. Power off first, then seat the ribbon cable.', alt: 'HeyMate pointing at the camera port on a Raspberry Pi diagram.' },
    rows: [
      ['Price', 'Free. MIT licensed.', 'Free with daily limits. Pro $20 a month, Max $100 a month ($16 and $80 billed yearly).'],
      ['Usage limits', 'Only your AI provider’s.', 'Free resets daily. Pro gives “50x more usage than free,” Max “250x.”'],
      ['The AI behind it', 'Your choice: ChatGPT through Codex, Claude, or any compatible API, including a local model.', 'HeyClicky chooses the models.'],
      ['Platforms', 'Mac: macOS 14.2 or later, Apple silicon and Intel.', 'Mac (macOS 14.2 or later) and Windows 10 and 11.'],
      ['Points and draws', 'Yes. Diagrams, photo timelines and 3D models over your desktop.', 'Yes. Draws on your screen to point the way.'],
      ['Does tasks for you', 'Yes. Drives Mac apps by voice and runs longer jobs in the background, with sending, deleting and paying always asking first.', 'Yes. Agents that do tasks for you.'],
      ['Your data', 'Chats and memory stay in a folder on your Mac. No HeyMate account.', 'Screenshots are not stored; basic text summaries are kept for context. Account required.'],
      ['Source code', 'Public on GitHub.', 'Not stated on its site.'],
    ],
    features: ['ask', 'point', 'draw', 'byo', 'notch', 'open'],
    theirWin: {
      head: 'When HeyClicky is the better pick',
      body: 'HeyClicky runs on Windows as well as Mac, and one account covers both. It also needs no AI setup: you sign in and go. If you would rather pay a monthly fee than connect your own ChatGPT or Claude, or you need it on a PC, HeyClicky is the simpler choice.',
    },
    faq: [
      ['How is HeyMate different from HeyClicky?', 'Same idea, different deal. HeyMate is open source, free, and runs on the AI account you already have, so there are no usage tiers. It also lives in the MacBook notch with everyday tools like music, a file shelf and clipboard history. HeyClicky is a paid service that also runs on Windows.'],
      ['Do I need an AI subscription?', 'You need one AI connection: a ChatGPT plan with Codex, a Claude plan, or an API key for any compatible model, including one running locally on your Mac. HeyMate walks you through it in Brain, and there is a no-key demo in onboarding so you can see it work first.'],
      sharedFaq.macs, sharedFaq.private, sharedFaq.install,
    ],
    sources: [
      ['HeyClicky home and pricing', 'https://heyclicky.com/'],
    ],
    related: ['skydive', 'notchnook'],
  },
  {
    slug: 'sky',
    name: 'Sky',
    vendor: 'Software Applications Inc.',
    title: 'Sky for Mac Alternative You Can Download Today | HeyMate',
    description: 'Sky, the screen-aware Mac assistant from the team behind Shortcuts, was bought by OpenAI before it opened to everyone. HeyMate is a free, open-source Mac app that understands your screen and acts across apps today.',
    card: 'The screen-aware Mac assistant from the makers of Shortcuts. OpenAI bought the team in October 2025.',
    eyebrow: 'Sky alternative · Free and open source',
    h1: 'Waited for Sky? HeyMate is ready now.',
    lede: 'Sky, from the team that made Workflow and Shortcuts, showed an AI that understands what is on your Mac’s screen and acts across your apps. OpenAI bought the company before Sky opened to everyone. HeyMate is a free, open-source app built around the same idea, and you can install it today.',
    hero: { kind: 'mac', img: 'board', ask: '“Show me the board in 3D.”', reply: 'Here it is. The camera port is the ribbon slot on the left.', alt: 'HeyMate showing a labelled circuit board as a 3D model on a MacBook.' },
    rows: [
      ['Can I get it?', 'Yes. Download it now, or install with Homebrew.', 'No public release before OpenAI bought the company in October 2025.'],
      ['Where it is going', 'Open source, with releases every week or two.', 'OpenAI said it would bring Sky’s Mac integration into ChatGPT.'],
      ['Understands your screen', 'Yes. Ask about anything on screen by voice.', 'Yes, as shown in its preview.'],
      ['Acts across apps', 'Yes. Drives Mac apps by voice, asking first before anything that sends, deletes or pays.', 'Yes, as shown in its preview.'],
      ['Price', 'Free. MIT licensed.', 'Never announced.'],
      ['Source code', 'Public on GitHub.', 'Closed.'],
    ],
    features: ['ask', 'drive', 'draw', 'point', 'byo', 'local'],
    theirWin: {
      head: 'If you still want Sky',
      body: 'Sky’s team now works at OpenAI, and OpenAI has since shipped Skydive in the ChatGPT Mac app for Pro and Business Premium plans. If you are on one of those plans, it is worth a look. <a href="/alternatives/skydive">See how HeyMate compares with Skydive</a>.',
    },
    faq: [
      ['What happened to Sky?', 'OpenAI announced on 23 October 2025 that it had acquired Software Applications Incorporated, the maker of Sky, and said it would bring Sky’s macOS integration into ChatGPT. Sky had been shown in preview but had not opened to the public.'],
      ['Is HeyMate made by the Sky team?', 'No. HeyMate is an independent open-source project. It shares the idea of an assistant that understands your screen, not any code or design.'],
      sharedFaq.free, sharedFaq.macs, sharedFaq.install,
    ],
    sources: [
      ['OpenAI: OpenAI acquires Software Applications Incorporated', 'https://openai.com/index/openai-acquires-software-applications-incorporated/'],
      ['TechCrunch: OpenAI buys Sky, an AI interface for Mac', 'https://techcrunch.com/2025/10/23/openai-buys-sky-an-ai-interface-for-mac/'],
    ],
    related: ['skydive', 'heyclicky'],
  },
  {
    slug: 'wispr-flow',
    name: 'Wispr Flow',
    vendor: 'Wispr',
    title: 'Free, Local Wispr Flow Alternative for Mac Dictation | HeyMate',
    description: 'HeyMate gives your Mac free dictation that runs on device with Parakeet on Apple silicon and types into any app. No weekly word cap, no monthly plan, open source, plus a screen-aware AI assistant.',
    card: 'Cloud dictation that polishes your words, on Mac, Windows, Linux, iPhone and Android.',
    eyebrow: 'Wispr Flow alternative · Free and open source',
    h1: 'Free dictation that stays on your Mac.',
    lede: 'Wispr Flow is polished cloud dictation for every platform. If you are on a Mac and want speech to text without a monthly plan or sending your voice to a server, HeyMate’s dictation runs on your Mac with Parakeet, types into whatever field you are in, and comes with a whole screen-aware assistant.',
    hero: { kind: 'shot', img: 'voice-v1', alt: 'HeyMate Voice settings with local listening and speaking choices.', caption: 'Listening and speaking both run on your Mac on Apple silicon.' },
    rows: [
      ['Price', 'Free. MIT licensed.', 'Free with a weekly word allowance. Pro $15 a month, or $12 a month billed annually.'],
      ['Where your voice is processed', 'On your Mac with Parakeet on Apple silicon. Apple Speech is the fallback and stays local when your language supports it.', '“Transcription always happens in the cloud.”'],
      ['Word limits', 'None.', 'Free has a weekly limit. Pro is unlimited.'],
      ['How you start', 'Hold fn, talk, let go.', 'Hold fn, talk, let go.'],
      ['Styles', 'Smart or literal, plus words it learns from you.', 'AI rewrites speech into polished text.'],
      ['Platforms', 'Mac: macOS 14.2 or later.', 'Mac, Windows, Linux, iPhone, iPad and Android.'],
      ['Beyond dictation', 'Ask about your screen, see answers drawn, let it drive apps, notch tools.', 'Also sells a meeting notetaker.'],
      ['Source code', 'Public on GitHub.', 'Not stated on its site.'],
    ],
    features: ['dictate', 'voice', 'ask', 'local', 'notch', 'open'],
    theirWin: {
      head: 'When Wispr Flow is the better pick',
      body: 'Wispr Flow runs on your phone and on Windows and Linux too, and it is built around rewriting what you say into clean, formatted writing. It also offers team plans, SOC 2 Type II and ISO 27001. If you dictate across several devices or need that paperwork for work, it earns its fee.',
    },
    faq: [
      ['Does HeyMate dictation work offline?', 'On Apple silicon Macs, Parakeet listening downloads once and then runs on your Mac. Apple Speech is the fallback; it uses on-device recognition when your language supports it and can otherwise contact Apple.'],
      ['How do I start dictating?', 'Put your cursor in any text field, hold fn, talk, and let go. HeyMate pastes the finished text into that field and puts your clipboard back the way it was. It will not type into password fields. You can pick a different key in Settings › Shortcuts.'],
      sharedFaq.free, sharedFaq.macs, sharedFaq.install,
    ],
    sources: [
      ['Wispr Flow pricing', 'https://wisprflow.ai/pricing'],
      ['Wispr Flow privacy', 'https://wisprflow.ai/privacy'],
    ],
    related: ['notchnook', 'heyclicky'],
  },
  {
    slug: 'notchnook',
    name: 'NotchNook',
    vendor: 'lo-fi cafe',
    title: 'Free, Open-Source NotchNook Alternative with AI | HeyMate',
    description: 'HeyMate turns your MacBook notch into a home for music, a file shelf with AirDrop, clipboard history, timers and calendar, plus an AI you can ask about anything on screen. Free, open source, Intel too.',
    card: 'A paid notch utility for music, calendar and files, with a 48-hour trial.',
    eyebrow: 'NotchNook alternative · Free and open source',
    h1: 'A free notch app with an AI mate inside.',
    lede: 'NotchNook turns the MacBook notch into a place for music, calendar and files. HeyMate’s notch does that too, with music controls, a file shelf with AirDrop, clipboard history, timers, calendar, battery, volume and brightness. Then it goes further: ask it about anything on your screen and it answers out loud.',
    hero: { kind: 'shot', img: 'reel-notch', alt: 'The HeyMate notch showing a trip answer as a row of photos above the spoken reply.', caption: 'Ask from the notch and the answer drops down with it.' },
    rows: [
      ['Price', 'Free. MIT licensed.', 'Pro $15 lifetime or $3 a month. Classic $10 lifetime or $2 a month. 48-hour free trial.'],
      ['Macs', 'macOS 14.2 or later, Apple silicon and Intel. A top-center pill on Macs without a notch.', 'Pro needs macOS 14.6 or later on Apple silicon. Classic also runs on Intel.'],
      ['How many Macs', 'As many as you like.', 'Two Macs per license.'],
      ['Notch tools', 'Music, file shelf with AirDrop, clipboard history, timers, calendar, battery, volume and brightness, camera mirror, downloads.', 'Music, calendar with join buttons, files and a tray, Live Activities.'],
      ['AI', 'A full assistant: ask about your screen, hear the answer, see it drawn, let it drive apps.', 'Approve Claude Code and Codex requests from the notch.'],
      ['Source code', 'Public on GitHub.', 'Not stated on its site.'],
    ],
    features: ['notch', 'ask', 'draw', 'dictate', 'byo', 'open'],
    theirWin: {
      head: 'When NotchNook is the better pick',
      body: 'If you want a polished notch utility and no AI at all, NotchNook is focused on exactly that, with Liquid Glass styling, Live Activities and a Windows version. If you only want free notch widgets, the open-source Boring Notch is worth a look too. HeyMate is for people who want the notch and an assistant in one app.',
    },
    faq: [
      ['Can I turn the notch tools on and off?', 'Yes. Each notch tool is optional, so you can keep just music and the file shelf, or everything.'],
      ['Does it work on a Mac without a notch?', 'Yes. HeyMate shows a small pill at the top center of the screen and opens the same panel from there.'],
      sharedFaq.free, sharedFaq.private, sharedFaq.install,
    ],
    sources: [
      ['NotchNook by lo.cafe', 'https://lo.cafe/notchnook'],
    ],
    related: ['heyclicky', 'wispr-flow'],
  },
];

const blogCompares = [
  ['Raycast', '/blog/heymate-vs-raycast', 'Launcher, AI chat and extensions.'],
  ['Alfred', '/blog/heymate-vs-alfred', 'Keyboard workflows and snippets.'],
  ['Apple Shortcuts', '/blog/heymate-vs-apple-shortcuts', 'Automations you build step by step.'],
  ['Claude Cowork', '/blog/heymate-vs-claude-cowork', 'Anthropic’s desktop agent for knowledge work.'],
];

const heroImg = {
  'capcut-drive': { src: '/assets/img/product/capcut-drive-1440.webp', srcset: '/assets/img/product/capcut-drive-720.webp 720w, /assets/img/product/capcut-drive-1440.webp 1440w', w: 3024, h: 1964 },
  camera: { src: '/assets/video/visual-answers/camera.png', w: 1182, h: 876 },
  board: { src: '/assets/video/visual-answers/board-960.webp', w: 960, h: 515 },
  'voice-v1': { src: '/assets/img/product/voice-v1.webp', w: 1536, h: 1024 },
  'reel-notch': { src: '/assets/img/product/reel-notch-972.webp', w: 972, h: 516 },
};

function heroFigure(h) {
  const img = heroImg[h.img];
  const srcset = img.srcset ? ` srcset="${img.srcset}" sizes="(max-width: 900px) 92vw, 52vw"` : '';
  const tag = `<img src="${img.src}"${srcset} alt="${esc(h.alt)}" width="${img.w}" height="${img.h}" fetchpriority="high" decoding="async">`;
  if (h.kind === 'consent') {
    return `<figure class="window alt-window">
        ${tag}
        <div class="consent">
          <small>${esc(h.app)} · You asked</small>
          <p>${esc(h.ask)}</p>
          <b>${esc(h.reply)}</b>
          <span class="consent-actions"><span class="pill pill-blue">Yes</span><span class="pill">Not now</span></span>
        </div>
      </figure>`;
  }
  if (h.kind === 'mac') {
    return `<figure class="mac alt-mac">
        <div class="mac-lid">
          <div class="mac-screen">
            ${tag}
            <div class="notch-ask">
              <span class="blob"><img src="/assets/img/faces/blobatar/tide.webp" alt="" width="22" height="22"></span>
              <span class="notch-q">${esc(h.ask)}</span>
              <span class="wave" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span>
            </div>
            <div class="answer">
              <svg class="hm-cursor" viewBox="0 0 16 16" aria-hidden="true"><path d="M8 .64 L1.28 14.72 L8 10.56 L14.72 14.72 Z"/></svg>
              <p>${esc(h.reply)}</p>
            </div>
          </div>
          <span class="mac-notch" aria-hidden="true"></span>
        </div>
        <div class="mac-base" aria-hidden="true"></div>
      </figure>`;
  }
  return `<figure class="alt-shot">
        ${tag}
        <figcaption>${esc(h.caption)}</figcaption>
      </figure>`;
}

function head({ title, description, url, jsonld }) {
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${esc(title)}</title>
  <meta name="description" content="${esc(description)}">
  <meta name="robots" content="index, follow, max-image-preview:large">
  <link rel="canonical" href="${url}">
  <meta property="og:site_name" content="HeyMate">
  <meta property="og:title" content="${esc(title)}">
  <meta property="og:description" content="${esc(description)}">
  <meta property="og:type" content="website">
  <meta property="og:url" content="${url}">
  <meta property="og:image" content="${origin}/assets/img/og-sky-v1.jpg">
  <meta property="og:image:width" content="1672">
  <meta property="og:image:height" content="941">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="${esc(title)}">
  <meta name="twitter:description" content="${esc(description)}">
  <meta name="twitter:image" content="${origin}/assets/img/og-sky-v1.jpg">
  <link rel="describedby" href="/llms.txt">
  <meta name="theme-color" content="#f4f4f2">
  <link rel="icon" href="/assets/img/icon/favicon-mischief-32.png?v=blue-1" type="image/png">
  <link rel="apple-touch-icon" href="/assets/img/icon/apple-touch-mischief.png?v=blue-1">
  <link rel="preload" as="font" type="font/woff2" href="/assets/fonts/figtree-1.woff2" crossorigin>
  <link rel="stylesheet" href="/css/fonts.css?v=1">
  <link rel="stylesheet" href="/css/landing.css?v=6">
  <link rel="stylesheet" href="/css/alternatives.css?v=1">
  <script type="application/ld+json">${JSON.stringify(jsonld)}</script>
  <link rel="stylesheet" href="/css/consent.css?v=1">
  <script defer src="/js/consent.js?v=1"></script>
</head>`;
}

const nav = `<body>
  <a class="skip" href="#main">Skip to content</a>
  <header class="nav">
    <div class="wrap nav-row">
      <a class="brand" href="/"><img src="/assets/img/icon/apple-touch-mischief.png" alt="" width="26" height="26">HeyMate</a>
      <nav aria-label="Primary">
        <a href="/#reels">What it does</a>
        <a href="/alternatives">Compare</a>
        <a href="/blog">Guides</a>
        <a href="${repo}" target="_blank" rel="noopener">GitHub <span aria-hidden="true">↗</span></a>
      </nav>
      <a class="btn btn-ink btn-sm" data-download href="${dmg}">Download</a>
    </div>
  </header>`;

const finale = (line) => `<section class="finale">
      <div class="wrap finale-inner">
        <h2>${line}</h2>
        <p>Free and open source. Download, connect your AI, and ask about the first thing on your screen.</p>
        <div class="cta-row cta-center">
          <a class="btn btn-light" data-download href="${dmg}">Download for Mac</a>
          <a class="btn btn-ghost-dark" href="${repo}" target="_blank" rel="noopener">Read the source <span aria-hidden="true">↗</span></a>
        </div>
        <p class="alt-brew">or <code>brew install umarsiddiqui/tap/heymate</code></p>
        <p class="finale-talk">Questions or ideas? <a href="https://chat.whatsapp.com/Klm4fLvHFE8DFq2HKkOY0k" target="_blank" rel="noopener">Join the WhatsApp group</a> or <a href="mailto:hello@sayheymate.com?subject=HeyMate%20feedback">email hello@sayheymate.com</a>.</p>
      </div>
    </section>`;

const footer = `<footer class="footer">
    <div class="wrap footer-row">
      <a class="brand" href="/"><img src="/assets/img/icon/favicon-mischief-32.png" alt="" width="20" height="20">HeyMate</a>
      <nav aria-label="Footer">
        <a href="/alternatives">Compare</a>
${pages.map(p => `        <a href="/alternatives/${p.slug}">${esc(p.name)} alternative</a>`).join('\n')}
        <a href="/blog">Guides</a>
        <a href="/changelog">Changelog</a>
        <a href="/privacy">Privacy</a>
        <a href="${repo}">Source <span aria-hidden="true">↗</span></a>
      </nav>
      <p>© 2026 HeyMate</p>
    </div>
  </footer>
  <script>
    (() => { const n = document.querySelector('.nav'); const f = () => n.classList.toggle('scrolled', scrollY > 8); addEventListener('scroll', f, { passive: true }); f(); })();
  </script>
  <script src="/js/downloads.js?v=5"></script>
</body>
</html>
`;

const appNode = {
  '@type': 'SoftwareApplication',
  '@id': `${origin}/#app`,
  name: 'HeyMate',
  operatingSystem: 'macOS 14.2 or later',
  applicationCategory: 'UtilitiesApplication',
  url: `${origin}/`,
  downloadUrl: dmg,
  isAccessibleForFree: true,
  offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
  license: 'https://opensource.org/license/mit',
  codeRepository: repo,
};

function page(p) {
  const url = `${origin}/alternatives/${p.slug}`;
  const jsonld = {
    '@context': 'https://schema.org',
    '@graph': [
      { '@type': 'WebPage', '@id': `${url}#page`, url, name: p.title, description: p.description, dateModified: checked, about: { '@id': `${origin}/#app` }, inLanguage: 'en' },
      appNode,
      { '@type': 'FAQPage', '@id': `${url}#faq`, mainEntity: p.faq.map(([q, a]) => ({ '@type': 'Question', name: q, acceptedAnswer: { '@type': 'Answer', text: strip(a) } })) },
      { '@type': 'BreadcrumbList', itemListElement: [
        { '@type': 'ListItem', position: 1, name: 'HeyMate', item: `${origin}/` },
        { '@type': 'ListItem', position: 2, name: 'Compare', item: `${origin}/alternatives` },
        { '@type': 'ListItem', position: 3, name: `${p.name} alternative`, item: url },
      ] },
    ],
  };
  const related = p.related.map(s => pages.find(x => x.slug === s));
  return `${head({ title: p.title, description: p.description, url, jsonld })}
${nav}

  <main id="main">
    <section class="hero wrap alt-hero">
      <div class="hero-copy">
        <p class="eyebrow"><a href="/alternatives">Compare</a> / ${esc(p.eyebrow)}</p>
        <h1>${p.h1}</h1>
        <p class="lede">${p.lede}</p>
        <div class="cta-row">
          <a class="btn btn-ink" data-download href="${dmg}">${apple}Download for Mac</a>
          <a class="btn btn-ghost" href="#compare">See the comparison <span aria-hidden="true">↓</span></a>
        </div>
        <p class="meta">Free · MIT licensed · macOS 14.2+ · Apple silicon and Intel</p>
      </div>
      ${heroFigure(p.hero)}
    </section>

    <section class="band" id="compare">
      <div class="wrap">
        <header class="section-head section-head-wide">
          <p class="eyebrow">Side by side</p>
          <h2>HeyMate and ${esc(p.name)}, honestly.</h2>
          <p>What each one costs, what it runs on, and what it does. Facts about ${esc(p.name)} come from the sources listed below, checked ${checkedLabel}. Plans change, so check theirs before you decide.</p>
        </header>
        <div class="alt-table-wrap">
          <table class="alt-table">
            <thead><tr><th scope="col"><span class="visually-hidden">Question</span></th><th scope="col" class="us">HeyMate</th><th scope="col">${esc(p.name)}</th></tr></thead>
            <tbody>
${p.rows.map(([k, a, b]) => `              <tr><th scope="row">${esc(k)}</th><td class="us" data-label="HeyMate">${esc(a)}</td><td data-label="${esc(p.name)}">${esc(b)}</td></tr>`).join('\n')}
            </tbody>
          </table>
        </div>
      </div>
    </section>

    <section class="band">
      <div class="wrap">
        <header class="section-head section-head-wide">
          <p class="eyebrow">What you get</p>
          <h2>Everything HeyMate does, free.</h2>
        </header>
        <ul class="alt-features">
${p.features.map(k => `          <li><h3>${feature[k][0]}</h3><p>${feature[k][1]}</p></li>`).join('\n')}
        </ul>
      </div>
    </section>

    <section class="band">
      <div class="wrap split split-narrow">
        <header class="section-head">
          <p class="eyebrow">Fair is fair</p>
          <h2 class="h2-sm">${esc(p.theirWin.head)}</h2>
        </header>
        <div class="alt-prose">
          <p>${p.theirWin.body}</p>
          <p>Either way, a good test takes ten minutes: give both the same small task in an app you know, and see which one gets you there with less fixing.</p>
        </div>
      </div>
    </section>

    <section class="band" id="faq">
      <div class="wrap split split-narrow">
        <header class="section-head">
          <p class="eyebrow">Questions</p>
          <h2 class="h2-sm">Before you switch.</h2>
        </header>
        <div class="alt-faq">
${p.faq.map(([q, a]) => `          <details><summary>${esc(q)}</summary><p>${a}</p></details>`).join('\n')}
        </div>
      </div>
    </section>

    <section class="band alt-more">
      <div class="wrap">
        <p class="eyebrow">Also compared</p>
        <ul class="alt-cards alt-cards-sm">
${related.map(r => `          <li><a href="/alternatives/${r.slug}"><b>${esc(r.name)} alternative</b><span>${esc(r.card)}</span></a></li>`).join('\n')}
          <li><a href="/alternatives"><b>All comparisons</b><span>Skydive, HeyClicky, Sky, Wispr Flow, NotchNook, Raycast and more.</span></a></li>
        </ul>
        <div class="alt-sources">
          <p><b>Sources</b>, checked ${checkedLabel}:</p>
          <ul>
${p.sources.map(([t, u]) => `            <li><a href="${u}" target="_blank" rel="noopener nofollow">${esc(t)}</a></li>`).join('\n')}
            <li><a href="${repo}#readme" target="_blank" rel="noopener">HeyMate README</a></li>
          </ul>
          <p>HeyMate is an independent open-source project, not affiliated with or endorsed by ${esc(p.vendor)}. ${esc(p.name)} is a trademark of its owner.</p>
        </div>
      </div>
    </section>

    ${finale(`Try HeyMate instead of ${esc(p.name)}.`)}
  </main>

  ${footer}`;
}

function hub() {
  const url = `${origin}/alternatives`;
  const title = 'HeyMate Alternatives and Comparisons: Skydive, HeyClicky, Sky and more';
  const description = 'How HeyMate, the free open-source AI assistant for Mac, compares with Skydive, HeyClicky, Sky, Wispr Flow, NotchNook, Raycast, Alfred, Apple Shortcuts and Claude Cowork.';
  const jsonld = {
    '@context': 'https://schema.org',
    '@graph': [
      { '@type': 'CollectionPage', '@id': `${url}#page`, url, name: title, description, dateModified: checked, inLanguage: 'en' },
      { '@type': 'ItemList', itemListElement: [...pages.map(p => [`${p.name} alternative`, `${origin}/alternatives/${p.slug}`]), ...blogCompares.map(([n, u]) => [`HeyMate vs ${n}`, `${origin}${u}`])].map(([name, u], i) => ({ '@type': 'ListItem', position: i + 1, name, url: u })) },
      appNode,
    ],
  };
  return `${head({ title, description, url, jsonld })}
${nav}

  <main id="main">
    <section class="wrap alt-hub-hero">
      <p class="eyebrow">Compare</p>
      <h1>One free app instead of three subscriptions.</h1>
      <p class="lede">HeyMate sees your screen, answers out loud, draws the explanation, drives your Mac apps, takes dictation and runs your notch. It is free and open source, and it uses the AI you already have. Here is how it stacks up, product by product.</p>
      <div class="cta-row">
        <a class="btn btn-ink" data-download href="${dmg}">${apple}Download for Mac</a>
        <a class="btn btn-ghost" href="${repo}" target="_blank" rel="noopener">View on GitHub <span aria-hidden="true">↗</span></a>
      </div>
    </section>

    <section class="band">
      <div class="wrap">
        <p class="eyebrow">Alternatives</p>
        <ul class="alt-cards">
${pages.map(p => `          <li><a href="/alternatives/${p.slug}"><small>${esc(p.vendor)}</small><b>${esc(p.name)} alternative</b><span>${esc(p.card)}</span><i aria-hidden="true">→</i></a></li>`).join('\n')}
        </ul>
      </div>
    </section>

    <section class="band">
      <div class="wrap">
        <p class="eyebrow">Side-by-side guides</p>
        <ul class="alt-cards alt-cards-sm alt-cards-4">
${blogCompares.map(([n, u, d]) => `          <li><a href="${u}"><b>HeyMate vs ${esc(n)}</b><span>${esc(d)}</span></a></li>`).join('\n')}
        </ul>
      </div>
    </section>

    <section class="band">
      <div class="wrap">
        <header class="section-head section-head-wide">
          <p class="eyebrow">What every comparison comes back to</p>
          <h2>Free, open, and yours.</h2>
        </header>
        <ul class="alt-features">
${['ask', 'draw', 'drive', 'dictate', 'notch', 'byo'].map(k => `          <li><h3>${feature[k][0]}</h3><p>${feature[k][1]}</p></li>`).join('\n')}
        </ul>
      </div>
    </section>

    ${finale('Your Mac, with a mate.')}
  </main>

  ${footer}`;
}

await fs.mkdir(path.join(root, 'alternatives'), { recursive: true });
await fs.writeFile(path.join(root, 'alternatives', 'index.html'), hub());
for (const p of pages) await fs.writeFile(path.join(root, 'alternatives', `${p.slug}.html`), page(p));

// Sitemap and llms.txt entries live between their own markers so the blog build leaves them alone.
const sitemapPath = path.join(root, 'sitemap.xml');
let sitemap = await fs.readFile(sitemapPath, 'utf8');
sitemap = sitemap.replace(/\s*<!-- alternatives:start -->[\s\S]*?<!-- alternatives:end -->/g, '');
const urls = ['/alternatives', ...pages.map(p => `/alternatives/${p.slug}`)];
const block = `  <!-- alternatives:start -->\n${urls.map(u => `  <url><loc>${origin}${u}</loc><lastmod>${checked}</lastmod></url>`).join('\n')}\n  <!-- alternatives:end -->\n`;
sitemap = sitemap.includes('  <!-- blog:start -->') ? sitemap.replace('  <!-- blog:start -->', block + '  <!-- blog:start -->') : sitemap.replace('</urlset>', block + '</urlset>');
await fs.writeFile(sitemapPath, sitemap);

const llmsPath = path.join(root, 'llms.txt');
let llms = await fs.readFile(llmsPath, 'utf8');
llms = llms.replace(/\n<!-- alternatives:start -->[\s\S]*?<!-- alternatives:end -->\n/g, '\n');
const llmsBlock = `\n<!-- alternatives:start -->\n## Alternatives\n\n- [All comparisons](${origin}/alternatives): How HeyMate compares with other Mac assistants, dictation and notch apps.\n${pages.map(p => `- [${p.name} alternative](${origin}/alternatives/${p.slug}): ${p.description}`).join('\n')}\n<!-- alternatives:end -->\n`;
llms = llms.includes('<!-- blog:start -->') ? llms.replace('\n<!-- blog:start -->', llmsBlock + '\n<!-- blog:start -->') : llms.replace('## Optional', llmsBlock + '\n## Optional');
llms = llms.replace(/\n{3,}/g, '\n\n');
await fs.writeFile(llmsPath, llms);

console.log(`Built /alternatives and ${pages.length} alternative pages, sitemap and llms.txt entries.`);
