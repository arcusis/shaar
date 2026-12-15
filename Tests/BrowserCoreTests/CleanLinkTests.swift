// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@Test func cleanLinkRemovesAmazonTracking() {
  let input = URL(
    string: "https://www.amazon.com/dp/B012345678/ref=abc?tag=store&psc=1&pd_rd_x=2&color=blue")!
  #expect(
    CleanLink.clean(input).absoluteString == "https://www.amazon.com/dp/B012345678?color=blue")
}

@Test func cleanLinkKeepsAmazonNamedNonAmazonPageData() {
  let address = "https://amazon.example.com/product/ref=manual?tag=category"
  let url = URL(string: address)!
  #expect(CleanLink.clean(url) == url)
}

@Test func cleanLinkRemovesURLCredentialsEvenWithoutTrackingParameters() {
  let input = URL(string: "https://user:secret@example.com/private")!

  let cleaned = CleanLink.clean(input)

  #expect(cleaned.absoluteString == "https://example.com/private")
  #expect(cleaned.user == nil)
  #expect(cleaned.password == nil)
}

@Test func cleanLinkPreservesQueryEncodingWhenRemovingCredentials() {
  let input = URL(
    string:
      "https://user:secret@storage.example.com/object%2Fprivate?download=https%3A%2F%2Fexample.com%2Ffile&sig=abc"
  )!

  #expect(
    CleanLink.clean(input).absoluteString
      == "https://storage.example.com/object%2Fprivate?download=https%3A%2F%2Fexample.com%2Ffile&sig=abc"
  )
}

@Test func cleanLinkRemovesSocialTrackingAndPreservesPageParameters() {
  #expect(
    CleanLink.clean(URL(string: "https://www.instagram.com/p/abc/?igsh=one&utm_source=x")!)
      .absoluteString
      == "https://www.instagram.com/p/abc/"
  )
  #expect(
    CleanLink.clean(URL(string: "https://x.com/user/status/123?s=20&t=abc&view=full")!)
      .absoluteString
      == "https://x.com/user/status/123?view=full"
  )
  #expect(
    CleanLink.clean(URL(string: "https://www.tiktok.com/@user/video/123?fbclid=abc")!)
      .absoluteString
      == "https://www.tiktok.com/@user/video/123"
  )
  #expect(
    CleanLink.clean(URL(string: "https://www.linkedin.com/posts/user_123?utm_campaign=abc")!)
      .absoluteString
      == "https://www.linkedin.com/posts/user_123"
  )
}

@Test func cleanLinkPreservesYouTubeParametersAndCleansShortLinks() {
  #expect(
    CleanLink.clean(URL(string: "https://www.youtube.com/watch?v=video&t=42s&si=share")!)
      .absoluteString
      == "https://www.youtube.com/watch?v=video&t=42s"
  )
  #expect(
    CleanLink.clean(URL(string: "https://youtu.be/video?si=share")!).absoluteString
      == "https://youtu.be/video"
  )
}

@Test func cleanLinkKeepsSiteParametersOnUnrelatedVideoNamedDomains() {
  for address in [
    "https://youtube.example.com/watch?si=chapter&v=123",
    "https://spotify.example.com/track?si=source",
  ] {
    let url = URL(string: address)!
    #expect(CleanLink.clean(url) == url)
  }
}

@Test func cleanLinkUnwrapsGoogleRedirectAndLeavesCleanURLUnchanged() {
  #expect(
    CleanLink.clean(
      URL(
        string:
          "https://www.google.com/url?q=https%3A%2F%2Fexample.com%2Fsearch%3Fq%3Dcats%26utm_source%3Dgoogle&sa=U"
      )!
    ).absoluteString
      == "https://example.com/search?q=cats"
  )
  let plain = URL(string: "https://example.com/search?q=cats&page=2")!
  #expect(CleanLink.clean(plain) == plain)
}

@Test func cleanLinkUnwrapsGoogleCountryDomainRedirects() {
  for host in ["www.google.co.uk", "google.de", "www.google.com.au"] {
    let wrapper = URL(
      string: "https://\(host)/url?q=https%3A%2F%2Fexample.com%2Fstory%3Futm_source%3Dgoogle"
    )!
    #expect(CleanLink.clean(wrapper).absoluteString == "https://example.com/story")
  }
  let lookalike = URL(string: "https://google.example.com/url?q=https%3A%2F%2Fexample.com")!
  #expect(CleanLink.clean(lookalike).host() == "google.example.com")
}

@Test func cleanLinkRemovesSpotifyShareParameter() {
  #expect(
    CleanLink.clean(URL(string: "https://open.spotify.com/track/id?si=share&foo=bar")!)
      .absoluteString
      == "https://open.spotify.com/track/id?foo=bar"
  )
}

@Test func cleanLinkCleansRegionalAmazonQueryAndReferralPath() {
  let input = URL(
    string:
      "https://www.amazon.co.uk/Desk-Lamp/dp/B0/ref=sr_1_1?keywords=lamp&ref_=nav&pf_rd_p=x&qid=1")!
  #expect(
    CleanLink.clean(input).absoluteString
      == "https://www.amazon.co.uk/Desk-Lamp/dp/B0?keywords=lamp&qid=1")
}

@Test func cleanLinkPreservesAmazonPathSeparators() {
  for (address, expected) in [
    ("https://www.amazon.com/dp/B0/", "https://www.amazon.com/dp/B0/"),
    ("https://www.amazon.com/gp//product/B0/?tag=store", "https://www.amazon.com/gp//product/B0/"),
    ("https://www.amazon.com/gp//product/B0/ref=share/", "https://www.amazon.com/gp//product/B0/"),
  ] {
    let input = URL(string: address)!
    #expect(CleanLink.clean(input).absoluteString == expected)
  }
}

@Test func cleanLinkMatchesTrackingKeysCaseInsensitivelyAndKeepsFragments() {
  #expect(
    CleanLink.clean(URL(string: "https://example.com/a?UTM_Source=x&FBCLID=y&id=7")!)
      .absoluteString == "https://example.com/a?id=7")
  #expect(
    CleanLink.clean(URL(string: "https://example.com/page?utm_medium=mail#section")!)
      .absoluteString == "https://example.com/page#section")
}

@Test func cleanLinkPreservesQueryEncodingWhenThereIsNoTracking() {
  let input = URL(
    string:
      "https://storage.example.com/object?download=https%3A%2F%2Fexample.com%2Ffile&sig=abc"
  )!
  #expect(CleanLink.clean(input).absoluteString == input.absoluteString)
}

@Test func cleanLinkPreservesEncodedValuesWhileRemovingTracking() {
  let retained = "sig=a%2Bb%2f%3D&url=https%3A%2F%2Fexample.org&flag&id=1&id=2"
  let input = URL(string: "https://example.com/?%75tm_source=x&\(retained)&ttclid=y#section")!
  #expect(CleanLink.clean(input).absoluteString == "https://example.com/?\(retained)#section")
}

@Test func cleanLinkTreatsEncodedSlashesAsPartOfAmazonPathSegments() {
  let input = URL(string: "https://amazon.com/a%2Fb%2Fref=book/ref%3Dshare?tag=store&id=1")!
  #expect(CleanLink.clean(input).absoluteString == "https://amazon.com/a%2Fb%2Fref=book?id=1")
}

@Test func cleanLinkRemovesEveryAdvertisingClickIdentifier() {
  let input = URL(
    string:
      "https://shop.example/item?gclid=1&msclkid=2&mc_cid=3&mc_eid=4&dclid=5&gbraid=6&wbraid=7&color=red"
  )!
  #expect(CleanLink.clean(input).absoluteString == "https://shop.example/item?color=red")
}

@Test func cleanLinkKeepsSiteSpecificKeysOnOtherSites() {
  for address in [
    "https://example.com/search?s=shoes&t=2",
    "https://box.com/file?s=1",
    "https://example.com/watch?si=1",
    "https://example.com/item?tag=blue&ref=home",
  ] {
    let url = URL(string: address)!
    #expect(CleanLink.clean(url) == url)
  }
  #expect(
    CleanLink.clean(URL(string: "https://mobile.twitter.com/user/status/1?s=20")!)
      .absoluteString == "https://mobile.twitter.com/user/status/1")
}

@Test func cleanLinkUnwrapsOnlyGoogleRedirectsToWebPages() {
  #expect(
    CleanLink.clean(URL(string: "https://www.google.com/url?q=javascript:alert(1)&utm_source=x")!)
      .absoluteString == "https://www.google.com/url?q=javascript:alert(1)")
  let search = URL(string: "https://www.google.com/search?q=https://example.com")!
  #expect(CleanLink.clean(search) == search)
  #expect(
    CleanLink.clean(
      URL(string: "https://google.com/url?q=https%3A%2F%2Fexample.com%2F%3Fgclid%3D1")!
    )
    .absoluteString == "https://example.com/")
}

@Test func cleanLinkTriesEveryGoogleRedirectCandidate() {
  let emptyQuery = URL(
    string:
      "https://www.google.com/url?sa=t&q=&url=https%3A%2F%2Fexample.com%2Fstory%3Futm_source%3Dx")!
  #expect(CleanLink.clean(emptyQuery).absoluteString == "https://example.com/story")
  let unsafeQuery = URL(
    string: "https://www.google.com/url?q=javascript:alert(1)&url=https%3A%2F%2Fexample.com%2F")!
  #expect(CleanLink.clean(unsafeQuery).absoluteString == "https://example.com/")
}

@Test func cleanLinkKeepsGoogleRedirectToHostlessURL() {
  let original = URL(string: "https://www.google.com/url?q=https:/missing-host")!
  #expect(CleanLink.clean(original) == original)
}

@Test func cleanLinkRemovesAdditionalCommonTrackingParameters() {
  let input = URL(
    string:
      "https://example.com/post?ttclid=1&twclid=2&yclid=3&li_fat_id=4&_hsenc=5&_hsmi=6&mkt_tok=7&ref_src=tw&ref_url=https%3A%2F%2Fx.com&page=3"
  )!
  #expect(CleanLink.clean(input).absoluteString == "https://example.com/post?page=3")
}

@Test func cleanLinkStripsDanglingEmptyQuery() {
  #expect(
    CleanLink.clean(URL(string: "https://example.com/page?")!).absoluteString
      == "https://example.com/page")
  #expect(
    CleanLink.clean(URL(string: "https://example.com/page?#section")!).absoluteString
      == "https://example.com/page#section")
}

@Test func cleanLinkUnwrapsGoogleURLParameterRedirectAndCapsDepth() {
  let classic = URL(
    string:
      "https://www.google.com/url?url=https%3A%2F%2Fexample.com%2Farticle%3Futm_source%3Dgoogle%26id%3D9&sa=t"
  )!
  #expect(CleanLink.clean(classic).absoluteString == "https://example.com/article?id=9")

  var nested = "https://example.com/final"
  for _ in 0..<5 {
    let encoded = nested.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
      .replacingOccurrences(of: "&", with: "%26")
      .replacingOccurrences(of: "=", with: "%3D")
      .replacingOccurrences(of: "?", with: "%3F")
      .replacingOccurrences(of: ":", with: "%3A")
      .replacingOccurrences(of: "/", with: "%2F")
    nested = "https://www.google.com/url?url=\(encoded)"
  }
  let capped = CleanLink.clean(URL(string: nested)!)
  #expect(capped.host() == "www.google.com")
}

@Test func cleanLinkRemovesAdAnalyticsAndEmailTrackingFromLongLinks() {
  let input = URL(
    string:
      "https://shop.example.com/products/jacket?size=m&color=navy&_gl=1*abc*_ga*MTIz&_ga=2.1.2"
      + "&gclsrc=aw.ds&srsltid=AfmBOo&gad_source=1&gad_campaignid=42&mibextid=Zxz2cZ"
      + "&__hstc=1.2.3&__hssc=1.1.1&__hsfp=99&_kx=abc.def&oly_enc_id=7&vero_id=8&irclickid=x1"
      + "&cjevent=c2&epik=dj0y&rdt_cid=r3&ysclid=y4&pk_campaign=spring&mtm_source=news"
      + "&hsa_acc=1&hsa_cam=2&__cft__%5B0%5D=AZX&__tn__=R&s_kwcid=AL!1&ef_id=e5#reviews")!

  #expect(
    CleanLink.clean(input).absoluteString
      == "https://shop.example.com/products/jacket?size=m&color=navy#reviews")
}

@Test func cleanLinkRemovesSiteSpecificShareTracking() {
  let cases = [
    (
      "https://www.youtube.com/watch?v=abc123&pp=ygUFaGVsbG8%3D&feature=shared&si=xyz&t=42",
      "https://www.youtube.com/watch?v=abc123&t=42"
    ),
    (
      "https://www.linkedin.com/posts/acme_update-activity-1?trk=public_post&trackingId=a%3D%3D"
        + "&refId=b&lipi=urn%3Ali&utm_source=share",
      "https://www.linkedin.com/posts/acme_update-activity-1"
    ),
    (
      "https://www.tiktok.com/@creator/video/123?_r=1&_t=8abc&sender_device=pc&is_from_webapp=1"
        + "&share_app_id=1233&lang=en",
      "https://www.tiktok.com/@creator/video/123?lang=en"
    ),
    (
      "https://www.reddit.com/r/swift/comments/abc/title/?share_id=Q1&utm_medium=android_app",
      "https://www.reddit.com/r/swift/comments/abc/title/"
    ),
    (
      "https://www.aliexpress.com/item/100.html?spm=a2g0o&scm=1007&pvid=p1&sku_id=55",
      "https://www.aliexpress.com/item/100.html?sku_id=55"
    ),
    (
      "https://www.amazon.com/Widget/dp/B0123/ref=sr_1_3?crid=2X&keywords=widget&sprefix=wid"
        + "&sr=8-3&th=1",
      "https://www.amazon.com/Widget/dp/B0123?keywords=widget&th=1"
    ),
  ]
  for (input, expected) in cases {
    #expect(CleanLink.clean(URL(string: input)!).absoluteString == expected)
  }
}

@Test func cleanLinkKeepsNewSiteSpecificKeysOnOtherSites() {
  let address =
    "https://docs.example.com/search?source=web&feature=export&spm=2&trk=7&share_id=9&sr=3"
  let url = URL(string: address)!
  #expect(CleanLink.clean(url) == url)
}

@Test func cleanLinkKeepsInstagramCarouselSlide() {
  #expect(
    CleanLink.clean(URL(string: "https://www.instagram.com/p/ABC/?img_index=2&igsh=MXx")!)
      .absoluteString == "https://www.instagram.com/p/ABC/?img_index=2")
}

@Test func cleanLinkRemovesTikTokShareParameters() {
  let input = URL(
    string:
      "https://www.tiktok.com/@creator/video/123?web_id=1&sec_user_id=2&checksum=3&timestamp=4"
      + "&user_id=5&share_author_id=6&share_scene=7&share_item_id=8&sharer_language=en&ug_btm=9"
      + "&_d=a&mid=b&link_reflow_popup_iteration_sharer=%7B%7D&lang=en")!
  #expect(
    CleanLink.clean(input).absoluteString == "https://www.tiktok.com/@creator/video/123?lang=en")
  let other = URL(string: "https://example.com/v?mid=1&user_id=2&timestamp=3")!
  #expect(CleanLink.clean(other) == other)
}

@Test func cleanLinkLimitsAmazonRulesToRetailHosts() {
  let query = "?tag=prod&creative=1&ref=y"
  for host in ["aws.amazon.com", "console.aws.amazon.com", "developer.amazon.co.uk"] {
    let url = URL(string: "https://\(host)/x\(query)")!
    #expect(CleanLink.clean(url) == url)
  }
  for host in ["amazon.de", "www.amazon.com", "smile.amazon.com", "m.amazon.co.uk", "a.amazon.com"]
  {
    let url = URL(string: "https://\(host)/dp/B0\(query)&th=1")!
    #expect(CleanLink.clean(url).absoluteString == "https://\(host)/dp/B0?th=1")
  }
}

@Test func cleanLinkRemovesGoogleMapsAndSearchTracking() {
  let cases = [
    (
      "https://www.google.com/maps/place/Cafe/@1,2,15z?entry=ttu&g_ep=EgoyMDI1&hl=en",
      "https://www.google.com/maps/place/Cafe/@1,2,15z?hl=en"
    ),
    (
      "https://maps.google.co.uk/?entry=ttu&q=cafe",
      "https://maps.google.co.uk/?q=cafe"
    ),
    (
      "https://www.google.com/search?q=cats&sca_esv=1&sxsrf=2&ved=3&ei=4&oq=cat&gs_lp=5"
        + "&sclient=gws&iflsig=6&uact=5&gs_lcrp=7&start=10",
      "https://www.google.com/search?q=cats&start=10"
    ),
  ]
  for (input, expected) in cases {
    #expect(CleanLink.clean(URL(string: input)!).absoluteString == expected)
  }
  for address in [
    "https://www.google.com/other?ved=1&entry=2&ei=3",
    "https://www.google.com/mapsfoo?entry=1",
    "https://google.example.com/search?ved=1",
  ] {
    let url = URL(string: address)!
    #expect(CleanLink.clean(url) == url)
  }
}

@Test func cleanLinkRemovesRedditFacebookAndSpotifyShareParameters() {
  let cases = [
    (
      "https://www.reddit.com/r/swift/comments/abc/?ref=share&ref_source=link&share_id=1&context=3",
      "https://www.reddit.com/r/swift/comments/abc/?context=3"
    ),
    (
      "https://www.facebook.com/story.php?story_fbid=1&id=2&rdid=x&share_url=y&mibextid=z",
      "https://www.facebook.com/story.php?story_fbid=1&id=2"
    ),
    (
      "https://open.spotify.com/track/id?si=a&pi=b&nd=1&t=5",
      "https://open.spotify.com/track/id?t=5"
    ),
  ]
  for (input, expected) in cases {
    #expect(CleanLink.clean(URL(string: input)!).absoluteString == expected)
  }
  let other = URL(string: "https://example.com/p?ref=share&ref_source=x&rdid=1&pi=2")!
  #expect(CleanLink.clean(other) == other)
}
