// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

extension ThreadModel {
    /// Reads again the messages shown from their parts (their text first): once the whole message
    /// has come, its attachments and pictures show, its text staying in view meanwhile.
    func readShownFromParts() async {
        let waiting = items.filter { $0.content?.fromParts == true && !$0.isLoading }.map(\.id)
        for id in waiting {
            guard let read = await read(id), !read.message.fromParts,
                let index = items.firstIndex(where: { $0.id == id })
            else { continue }
            items[index].content = read.content
            items[index].failed = false
            if read.message.picturesAllowed { allowListedPictures(id) }
            await addPictures(read.pictures, to: id, for: read.content.source)
        }
    }
}
