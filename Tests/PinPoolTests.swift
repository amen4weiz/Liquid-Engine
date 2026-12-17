import Foundation

@main
struct PinPoolTests {
    static func url(_ path: String) -> URL { URL(string: "https://i.pinimg.com/" + path)! }

    static func main() {
        var pool = PinPool()
        pool.merge([URL(string: "http://i.pinimg.com/a.jpg")!,
                    URL(string: "https://i.pinimg.com.example.org/b.jpg")!,
                    url(""), url("originals/"), url("236x/"),
                    url(String(repeating: "a", count: 4100))])
        precondition(pool.remaining == 0 && pool.draw() == nil)

        let small = url("236x/ab/cd/e.jpg")
        let original = url("originals/ab/cd/e.jpg?signature=test")
        let wide = url("736x/AB/CD/E.webp?x=2")
        var cards = PinPool()
        let linked = PinCandidate(url: small, pinID: "123")
        let repost = PinCandidate(url: wide, pinID: "789")
        cards.merge([PinCandidate(url: original), linked, PinCandidate(url: wide, pinID: "0123")])
        cards.merge([original])
        precondition(cards.remaining == 1 && cards.drawCandidate() == linked)
        cards.merge([repost])
        precondition(cards.drawCandidate() == nil)
        cards = PinPool()
        cards.merge([original])
        cards.merge([linked])
        cards.merge([repost, linked])
        precondition(cards.remaining == 1 && cards.drawCandidate() == repost)

        pool.merge([wide, small, url("75x75/ab/cd/e.png")])
        precondition(pool.remaining == 1 && pool.draw() == wide && pool.draw() == nil)
        precondition(cards.seen == pool.seen)
        pool.merge([original, small])
        precondition(pool.remaining == 0 && pool.draw() == nil)
        let other = url("736x/ff/cd/e.jpg")
        pool.merge([other, wide])
        precondition(pool.remaining == 1 && pool.draw() == other)
        precondition(pool.draw() == nil)
        var restored = PinPool(seen: pool.seen)
        restored.merge([original, wide, other])
        precondition(restored.draw() == nil && pool.seen.allSatisfy { $0.count == 16 })
        let retry = url("736x/retry.jpg")
        pool.merge([retry])
        pool.reject(retry)
        precondition(pool.draw() == nil)
        pool.merge([retry])
        precondition(pool.draw() == retry)

        let batch = (0..<18).map { url("736x/photos/\($0).jpg") }
        var issued = Set<URL>()
        for i in batch.indices {
            pool.merge(batch.shuffled())
            guard let next = pool.draw() else { preconditionFailure("Missing pin") }
            precondition(issued.insert(next).inserted)
            precondition(pool.remaining == batch.count - i - 1)
        }
        precondition(issued == Set(batch))
        for _ in 0..<50 {
            pool.merge(batch.shuffled())
            precondition(pool.remaining == 0 && pool.draw() == nil)
        }
        let new = url("originals/fresh.jpg")
        pool.merge([new] + batch)
        precondition(pool.remaining == 1 && pool.draw() == new && pool.draw() == nil)

        pool = PinPool()
        pool.merge((0..<256).map { url("photos/\($0).jpeg") })
        precondition(pool.remaining == 128)
        pool.discardPending()
        precondition(pool.remaining == 0)
        let many = (0..<512).map { url("photos/new-\($0).jpeg") }
        for item in many {
            pool.merge([item])
            precondition(pool.draw() == item)
        }
        precondition(pool.seen.count == 256)
        pool.merge(Array(many.suffix(256)))
        precondition(pool.draw() == nil)
        pool.merge([many[0]])
        precondition(pool.draw() == many[0])
        print("PinPool passed. CDN variants, no fallback on exhaustion, fresh arrivals, rejection, restart and bounded history.")
    }
}
