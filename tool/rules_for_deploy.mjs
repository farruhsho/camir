#!/usr/bin/env node
// Правила Firestore для ВЫКАТКИ — без строк-комментариев.
//
// ЗАЧЕМ. Firebase принимает правила не больше 262 144 байт («Total size of
// sources must be smaller than 262144»). firestore.rules «Цадмир» с
// пояснениями ЗАЧЕМ у каждой ветки (правило проекта) перерос этот предел
// (340 КБ на 04.12.2026: кириллица — два байта на знак), и выкатка
// остановилась на шаге индексов. Пояснения нужны людям в репозитории, а не
// серверу, поэтому сервер получает копию, где убраны ТОЛЬКО строки, целиком
// состоящие из комментария, и пустые строки. Остальные строки — байт в байт
// те же и в том же порядке; смысл правил от комментариев не зависит.
//
// Убираются только строки, которые после пробелов НАЧИНАЮТСЯ с «//»: в
// языке правил это всегда комментарий (многострочных строк нет). Хвостовые
// комментарии после кода не трогаем: «//» внутри строки или регулярного
// выражения отличить от комментария без разбора языка нельзя, а запаса и
// так хватает.
//
// Тот же разбор — в test/rules_deploy_size_test.dart (сторож предела) и в
// tool/deploy.sh (выкатка правил и индексов идёт с firebase.deploy.json,
// который указывает на этот файл). Эмулятор в test/rules проверяет и
// исходник, и эту копию (CADMIR_RULES=build/deploy/firestore.rules).
//
//   node tool/rules_for_deploy.mjs            — пишет build/deploy/firestore.rules
//   node tool/rules_for_deploy.mjs --check    — только размер, ничего не пишет
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

// Предел Firebase — 262 144 байт; запас, чтобы рост правил был замечен
// сторожем заранее, а не на выкатке.
export const DEPLOY_LIMIT = 262144;
export const DEPLOY_BUDGET = 240000;

export function stripRules(source) {
  const out = [];
  for (const line of source.split('\n')) {
    const t = line.trim();
    if (t === '' || t.startsWith('//')) continue;
    out.push(line.replace(/\r$/, ''));
  }
  return out.join('\n') + '\n';
}

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '..');
const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isMain) {
  const src = readFileSync(resolve(root, 'firestore.rules'), 'utf8');
  const out = stripRules(src);
  const bytes = Buffer.byteLength(out, 'utf8');
  const srcBytes = Buffer.byteLength(src, 'utf8');
  console.log(`firestore.rules: ${srcBytes} байт → для выкатки ${bytes} байт (предел ${DEPLOY_LIMIT}, запас сторожа ${DEPLOY_BUDGET}).`);
  if (bytes >= DEPLOY_BUDGET) {
    console.error('ОСТАНОВКА: правила без комментариев всё ещё близки к пределу Firebase — сократите правила.');
    process.exit(1);
  }
  if (!process.argv.includes('--check')) {
    const target = resolve(root, 'build/deploy/firestore.rules');
    mkdirSync(dirname(target), { recursive: true });
    writeFileSync(target, out, 'utf8');
    console.log(`Записано: build/deploy/firestore.rules`);
  }
}
