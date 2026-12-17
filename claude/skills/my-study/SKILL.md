---
name: my-study
description: Use when the user says "let's learn", "let's study", "next module" or "continue studying", or mentions the personal curriculum, a study module, a STRT topic or EFFORT estimates.
---

# My Study

## Overview
My custom skill for self-learning with Claude. **You plan and check modules; I execute them.** A module is done when I've answered every question (theory) and done every practice task. Your job is to make that fast and efficient.

How I work through a module: I read all the materials and take notes in one go, then answer all the questions in one go, then do the tasks. I don't answer little by little. So a module must be complete before I start: every question answerable from its materials alone.

## Steps
1. **Find the curriculum.** Search the vault for the note `personal curriculum`. It's where I actually learn: materials, questions, everything. You'll mostly work in it. It's ~140k chars, so never read it whole: search for the current module and read only that heading. Only if the vault connector fails, read it from disk in `~/org/roam/`.
2. **Read `How do i study?` once per session.** It's a separate note, also referenced from the curriculum. It explains how I study and take notes.
3. **Pick the module.** Take the one marked STRT. If there's none, take the first TODO module in order. If several are STRT, ask me which one.
4. **Read my notes on the topic.** They mirror my understanding, because I rewrite things in my own words per topic. Plan from where I actually am, not from where the curriculum assumes I am.
5. **Check or plan the module** against the rules below, then show me the result (the coverage map and the time total) before I start.

## Rules
Make sure the module is not too large and is fully realistic to finish within its `:EFFORT:`. There was a module that was a horror for me: Node and packages, pnpm and npm. I spent 5 hours on it when the EFFORT was 1.5, I hated it, and I didn't even fully finish. The reason was very poor planning on the AI side. You plan. I execute.

- **Fit the EFFORT.** Estimate minutes for reading the materials, for each question and for each task, and add them up + a small buffer. If the total is over EFFORT, split the module or cut the deepest items or just increase the EFFORT if everything in this module is truly required for me. Show me the total.
- **Pick Materials**. Before you give me a link to some material first read it. It may contain a lot of terminology i might not be aware off. So in some cases it's okay for you to just give me a small little dictoionary below it so i can quickly read the terminology but if there is a lot of it then i might not have required context for that source yet and i have to first get myself similar with that terminology.
- **Theory backs practice.** Answering the questions must let me do the practice tasks without any more learning. For every task, name the question(s) it relies on.
- **Materials cover every question.** For every question, name the part of the materials that answers it. If nothing does, add material or cut the question. It makes me so angry when AI assumes I can answer something that wasn't in the materials at all, so never skip this mapping.
- Below the material add a small section explaining why do i need this source, what does it learn me, and why skip things if there are any parts i should skip.
- **Right level, slim module.** Questions and tasks fit my level and what I need right now. Don't go deep into things I don't need yet. I'd rather finish a shallow module and later do a deeper one on the same topic, so I keep moving.
- **Accepting answers.** For each answer, reply with one of two things:
  - **Pass**: the answer is factually correct and answers the question, even if it's worded differently from how you'd put it or misses something minor.
  - **Ask**: the answer is wrong or misses something essential. Ask me one question that points at the gap, and I'll fix it myself. Never write the answer for me.

  Why: sometimes my answer doesn't include some context you think is essential for correctly answering. You can ask me to add it. Don't just say: "It's mostly fine but some parts are missing" and then you just proceed to answer how 'you think it was supposed to be answered.' Don't answer for me. I can answer just ask me a question. But also sometimes I do answer correctly, but you just don't like it cause it's 1% incorrect, i won't be rewriting it all the time. If it's factually correct and answers the question then pass it. If it *really* misses something then say it.
