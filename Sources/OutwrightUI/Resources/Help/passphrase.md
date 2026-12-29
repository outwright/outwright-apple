---
id: passphrase
title: Choosing a passphrase
---
# Choosing a passphrase

A backup file is locked with a passphrase you choose. Anyone who has the file and guesses the passphrase gets every account, password and key in it, so Outwright asks for one that can't be guessed: a sentence.

## Write a sentence

Pick a sentence only you would think of, seven words or more, and make it unusual. A few longer words help, and so does a word in your own language. For example: "Our neighbour's tortoise escaped twice during the Midsummer barbecue." Don't use this one; it is printed here.

## Why a sentence

A password like `Tr0ub4dor&3` is hard to remember and easier to guess than it looks, because guessing programs try such swaps first. A sentence is long, and length is what costs a guesser time. You remember it because it means something to you.

## How Outwright judges it

Outwright counts what each word and character would cost to guess, and asks for at least 130 bits. A common English word counts as much as picking it from a list of 7,776 words; any other word counts letter by letter. That comes to about seven ordinary words. A common password, a word with a year, or a word typed twice counts for little.

The count is generous to sentences: a guesser who knows how people write does better than picking words at random. Against such a guesser, a sentence that passes is still worth about 60 bits, and at a million guesses a second that takes some tens of thousands of years.

## Keep it apart from the file

Write it down, and keep it somewhere other than the file. Without it the file can't be opened, and nobody, not Outwright either, can open it for you.
